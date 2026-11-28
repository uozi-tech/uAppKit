#if os(macOS)
import AppKit
import Observation
import SwiftUI
import XCTest
@testable import UAppKitBridge
@testable import UPaneGroups

/// 2.2.0 新增的两条拖拽路径上，拖拽状态同样由会话结束回调清掉，不靠轮询鼠标按键：
/// - 窗口级标签条 `UWindowTabStrip`（chip 与编辑组标签条同一个实现）；
/// - 跨模型移交：标签被另一个窗口接走（`detachTab` + `insertTab`），来源 chip 在会话结束前就被拆掉。
///
/// 真实拖拽会话要真的按住鼠标，起会话那一步换成替身；会话结束按 AppKit 的做法手动回调。
@MainActor
final class UPaneTabDragEndPathsTests: XCTestCase {
    private let fakeSession = unsafeBitCast(NSObject(), to: NSDraggingSession.self)   // 实现里不读它
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        await MainActor.run {
            for window in windows { window.contentView = nil; window.orderOut(nil) }
            windows.removeAll()
        }
    }

    private func host(_ view: some View, at origin: NSPoint, size: NSSize) -> (NSWindow, NSView) {
        let window = NSWindow(contentRect: NSRect(origin: origin, size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: view)
        window.contentView = hosting
        windows.append(window)
        settle(window)
        return (window, hosting)
    }

    private func settle(_ window: NSWindow) {
        window.layoutIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    }

    private func probes(in view: NSView) -> [DragSourceProbeView] {
        ((view as? DragSourceProbeView).map { [$0] } ?? view.subviews.flatMap { probes(in: $0) })
            .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    private func send(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) {
        NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)!)
    }

    /// 按住第 `index` 枚 chip 拖出死区，返回它的拖拽源。
    private func drag(chip index: Int, in hostView: NSView, window: NSWindow) throws -> DragSourceProbeView {
        let all = probes(in: hostView)
        XCTAssertGreaterThan(all.count, index)
        for probe in all { probe.startSession = { _, _ in } }
        let probe = all[index]
        let frame = probe.convert(probe.bounds, to: nil)
        let press = NSPoint(x: frame.minX + 14, y: frame.midY)   // 靠左按，躲开关闭钮
        send(.leftMouseDown, at: press, in: window)
        send(.leftMouseDragged, at: NSPoint(x: press.x + 40, y: press.y - 30), in: window)
        return probe
    }

    // MARK: 窗口级标签条

    @Observable
    final class StripTabs {
        var ids: [UUID]
        init(_ ids: [UUID]) { self.ids = ids }
    }

    private struct StripHost: View {
        let tabs: StripTabs
        let stripID: UUID
        let onDragEnded: (UUID, NSPoint, Bool) -> Void
        var body: some View {
            HStack(spacing: 0) {
                UWindowTabStrip(
                    stripID: stripID, tabIDs: tabs.ids, activeTabID: tabs.ids.first, dragType: .plainText,
                    descriptor: { _ in UPaneTabDescriptor(title: "tab") },
                    onActivate: { _ in }, onRequestClose: { _ in }, onMove: { _, _ in },
                    onDragEnded: onDragEnded)
                Spacer(minLength: 0)
            }
            .frame(width: 600, height: 38)
        }
    }

    /// 窗口级标签条：拖拽状态留到会话结束，结束时先清共享状态、再把「有没有被接住」交给 app。
    func testWindowStripDragStateIsClearedByTheSessionEndBeforeTheAppIsTold() throws {
        let a = UUID(), b = UUID()
        let shared = UPaneDragState()
        var reported: [(UUID, NSPoint, Bool, UUID?)] = []
        let (window, hostView) = host(
            StripHost(tabs: StripTabs([a, b]), stripID: UUID()) { id, point, accepted in
                reported.append((id, point, accepted, shared.draggingTabID))
            }
            .environment(\.uPaneSharedDragState, shared),
            at: NSPoint(x: 200, y: 200), size: NSSize(width: 600, height: 38))

        let probe = try drag(chip: 1, in: hostView, window: window)
        XCTAssertEqual(shared.draggingTabID, b)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        XCTAssertEqual(shared.draggingTabID, b, "会话还没结束（鼠标在测试里一直是松开的），不能被轮询提前清掉")

        probe.draggingSession(fakeSession, endedAt: NSPoint(x: 5, y: 6), operation: [])
        XCTAssertNil(shared.draggingTabID)
        XCTAssertEqual(reported.count, 1)
        XCTAssertEqual(reported.first?.0, b)
        XCTAssertEqual(reported.first?.1, NSPoint(x: 5, y: 6))
        XCTAssertEqual(reported.first?.2, false, "没人接住：app 据此拖出成新窗口")
        XCTAssertNil(reported.first?.3 ?? nil, "回调 app 时共享拖拽状态已经清掉")
    }

    // MARK: 跨模型移交

    private func area(_ model: UPaneGroupsModel<TestPayload>) -> some View {
        UPaneGroupArea(
            model: model, dragType: .plainText,
            descriptor: { tab in UPaneTabDescriptor(title: tab.customTitle ?? "tab", icon: .system("doc")) },
            content: { _, _ in Color.clear },
            emptyGroup: { _ in Color.clear }, onRequestClose: { _ in })
    }

    /// 标签被另一个窗口接走：来源模型 `detachTab`、目标模型 `insertTab`，来源 chip 在会话结束前就被拆掉。
    /// 拖拽源撑到结束回调，两个窗口共用的拖拽状态照样清掉。
    func testHandoffToAnotherModelStillEndsTheSharedDragState() throws {
        let shared = UPaneDragState()
        let source = UPaneGroupsModel<TestPayload>()
        _ = source.openTab { UPaneTab(payload: .scratch, customTitle: "alpha") }
        let moving = source.openTab { UPaneTab(payload: .scratch, customTitle: "beta") }
        let target = UPaneGroupsModel<TestPayload>()
        _ = target.openTab { UPaneTab(payload: .scratch, customTitle: "gamma") }

        let (sourceWindow, sourceHost) = host(area(source).environment(\.uPaneSharedDragState, shared),
                                              at: NSPoint(x: 200, y: 200), size: NSSize(width: 600, height: 400))
        let (targetWindow, targetHost) = host(area(target).environment(\.uPaneSharedDragState, shared),
                                              at: NSPoint(x: 900, y: 200), size: NSSize(width: 600, height: 400))

        weak var probe = try drag(chip: 1, in: sourceHost, window: sourceWindow)
        XCTAssertEqual(shared.draggingTabID, moving)
        XCTAssertEqual(shared.draggingSourceGroupID, source.activeGroupID)

        // 目标窗口接住：app 在 onExternalTabDrop 里做的就是这两步。
        let tab = try XCTUnwrap(source.detachTab(moving))
        target.insertTab(tab)
        for _ in 0..<20 where probe?.window != nil { settle(sourceWindow) }
        settle(targetWindow)
        XCTAssertNil(probe?.window, "被接走的 chip 的拖拽源应已离开来源窗口")
        XCTAssertEqual(probes(in: targetHost).count, 2, "目标窗口多了一枚 chip")

        let live = try XCTUnwrap(probe, "会话进行中拖拽源不能随 chip 一起释放，否则结束回调无处可去")
        live.draggingSession(fakeSession, endedAt: .zero, operation: .move)
        XCTAssertNil(shared.draggingTabID)
        XCTAssertNil(shared.draggingSourceGroupID)
    }
}
#endif
