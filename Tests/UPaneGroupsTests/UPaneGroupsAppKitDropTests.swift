#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import UAppKitBridge
@testable import UPaneGroups

/// 标签条、分屏、窗口标签条的落点是 AppKit 的落点层（`.appKitDrop`），不是 SwiftUI 的 `.onDrop`：
/// `.onDrop` 收下之后要再过约 300ms 才结束拖动会话，松手后跟着光标的标签停在原地、标签条也不重画
/// （见 `UAppKitBridge/AppKitDropTarget.swift`）。
///
/// 系统的拖动会话测不了，这里照系统的路由找落点（`AppKitDropProbe`），把落点的回调按系统的顺序调一遍：
/// 每块地方由该接的那个落点接，结果和以前一样。
@MainActor
final class UPaneGroupsAppKitDropTests: XCTestCase {
    private let dragType = UTType.plainText

    private func host<V: View>(_ view: V, size: NSSize) -> (NSWindow, NSView) {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 200, y: 200), size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        settle(window)
        return (window, host)
    }

    private func settle(_ window: NSWindow) {
        window.layoutIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    }

    private func pasteboard(carrying tabID: UUID) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("UPaneGroupsAppKitDropTests-\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([UPaneTabDragPayload.pasteboardItem(tabID: tabID, type: dragType)]))
        return pasteboard
    }

    /// 落点 `layer` 内（左上为原点、y 向下）按比例取的一点，换成窗口坐标。
    private func point(in layer: NSView, x: CGFloat, y: CGFloat) -> NSPoint {
        layer.convert(NSPoint(x: layer.bounds.width * x, y: layer.bounds.height * y), to: nil)
    }

    private func layers<D>(_ type: D.Type, in view: NSView) -> [(layer: AppKitDropLayerView, delegate: D)] {
        AppKitDropProbe.dropLayers(in: view).compactMap { layer in (layer.delegate as? D).map { (layer, $0) } }
    }

    private func index(_ tab: UUID, in model: UPaneGroupsModel<TestPayload>) -> Int? { model.locateTab(tab)?.index }

    func testTabStripsAndPanesDropThroughAppKitLayers() throws {
        let model = UPaneGroupsModel<TestPayload>()
        let a = model.openTab { UPaneTab(payload: .scratch, customTitle: "alpha") }
        let b = model.openTab { UPaneTab(payload: .scratch, customTitle: "beta") }
        let c = model.openTab { UPaneTab(payload: .scratch, customTitle: "gamma") }
        let g1 = try XCTUnwrap(model.activeGroupID)
        model.splitGroup(g1)
        let d = model.openTab { UPaneTab(payload: .scratch, customTitle: "delta") }
        let g2 = try XCTUnwrap(model.locateTab(d)?.groupID)
        let dragState = UPaneDragState()
        let (window, hostView) = host(
            UPaneGroupArea(
                model: model, dragType: dragType,
                descriptor: { tab in UPaneTabDescriptor(title: tab.customTitle ?? "tab", icon: .system("doc")) },
                content: { _, _ in Color.clear },
                emptyGroup: { _ in Color.clear },
                onRequestClose: { _ in }).withDragState(dragState),
            size: NSSize(width: 800, height: 600))
        defer { window.contentView = nil }

        XCTAssertEqual(AppKitDropProbe.swiftUIDropTargetCount(in: hostView), 0,
                       "不能有 SwiftUI 的 `.onDrop`（它挂一个 `_PlatformDraggingDestinationView`）：松手后要多拖 300ms 才结束拖动")
        XCTAssertEqual(Set(layers(UPaneTabReorderDropDelegate.self, in: hostView).map(\.delegate.targetTabID)),
                       [a, b, c, d], "每枚标签一个落点")
        XCTAssertEqual(layers(UPaneTabStripDropDelegate.self, in: hostView).count, 2, "每条标签条一个落点")
        XCTAssertFalse(layers(UPaneGroupDropDelegate.self, in: hostView).isEmpty)
        for layer in AppKitDropProbe.dropLayers(in: hostView) {
            XCTAssertNil(layer.hitTest(NSPoint(x: layer.bounds.midX, y: layer.bounds.midY)), "点击穿过落点")
        }

        func chipLayer(_ tab: UUID) throws -> AppKitDropLayerView {
            try XCTUnwrap(layers(UPaneTabReorderDropDelegate.self, in: hostView).first { $0.delegate.targetTabID == tab }?.layer)
        }

        // ① 同组排序：a 拖到 c 的右半边松手 → 排到最后。
        dragState.beginSession(tabID: a, groupID: g1)
        let overC = point(in: try chipLayer(c), x: 0.75, y: 0.5)
        let reorder = AppKitDropProbe.drop(in: window, at: overC, pasteboard: pasteboard(carrying: a),
                                           expecting: try chipLayer(c))
        XCTAssertEqual(reorder, .init(operation: .move, accepted: true), "悬在标签上由那枚标签的落点接")
        XCTAssertEqual(index(a, in: model), 2)
        XCTAssertEqual(model.locateTab(a)?.groupID, g1)
        XCTAssertNil(dragState.draggingTabID, "松手清掉拖拽状态")
        settle(window)

        // ② 跨组拖到另一枚标签上：插到它前面。
        dragState.beginSession(tabID: b, groupID: g1)
        let overD = point(in: try chipLayer(d), x: 0.25, y: 0.5)
        XCTAssertEqual(AppKitDropProbe.drop(in: window, at: overD, pasteboard: pasteboard(carrying: b),
                                            expecting: try chipLayer(d))?.accepted, true)
        XCTAssertEqual(model.locateTab(b)?.groupID, g2)
        XCTAssertEqual(index(b, in: model), 0)
        settle(window)

        // ③ 标签条上标签以外的空白：由标签条的落点接，挪到那一组的最后，不分屏。
        let strip2 = try XCTUnwrap(layers(UPaneTabStripDropDelegate.self, in: hostView)
            .first { $0.delegate.groupID == g2 }?.layer)
        let lastChip = try chipLayer(d).convert(try chipLayer(d).bounds, to: strip2)
        let gap = strip2.convert(NSPoint(x: lastChip.maxX + 30, y: strip2.bounds.midY), to: nil)
        dragState.beginSession(tabID: c, groupID: g1)
        XCTAssertEqual(AppKitDropProbe.drop(in: window, at: gap, pasteboard: pasteboard(carrying: c),
                                            expecting: strip2)?.accepted, true,
                       "标签条的空白处由标签条的落点接")
        XCTAssertEqual(model.locateTab(c)?.groupID, g2)
        XCTAssertEqual(index(c, in: model), 2, "挪到最后")
        XCTAssertEqual(model.groupCount, 2, "标签条上松手不分屏")
        settle(window)

        // ④ 面板下沿：分屏落点按整组的坐标算（面板那一层要补上标签条的高度），拖到下沿往下分出一组。
        let paneLayers = layers(UPaneGroupDropDelegate.self, in: hostView).filter { $0.delegate.targetID == g2 }
        let bottomEdge = try XCTUnwrap(paneLayers.last).layer
        let nearBottom = point(in: bottomEdge, x: 0.5, y: 0.97)
        dragState.beginSession(tabID: a, groupID: g1)
        let destination = AppKitDropProbe.destination(in: window, at: nearBottom, pasteboard: pasteboard(carrying: a))
        XCTAssertTrue((destination as? AppKitDropLayerView)?.delegate is UPaneGroupDropDelegate,
                      "面板上由分屏的落点接")
        XCTAssertEqual(AppKitDropProbe.drop(in: window, at: nearBottom, pasteboard: pasteboard(carrying: a))?.accepted,
                       true)
        let g3 = try XCTUnwrap(model.locateTab(a)?.groupID)
        XCTAssertFalse([g1, g2].contains(g3), "拖到面板下沿分出一组（不是并进 g2）")
        // a 是 g1 剩下的最后一枚，拖走后 g1 收起：g2 在上、新的一组在下。
        XCTAssertEqual(model.groupIDs, [g2, g3])
        XCTAssertNil(dragState.hover)
    }

    /// 窗口级标签条：标签上、标签条空白处松手都由 AppKit 的落点接，交给 app 的 `onMove` 和以前一样。
    func testWindowTabStripDropsThroughAppKitLayers() throws {
        let ids = [UUID(), UUID(), UUID()]
        let shared = UPaneDragState()
        var moves: [(UUID, UPaneReorderSlot)] = []
        let (window, hostView) = host(
            HStack(spacing: 0) {
                UWindowTabStrip(
                    stripID: UUID(), tabIDs: ids, activeTabID: ids[0], dragType: dragType,
                    descriptor: { _ in UPaneTabDescriptor(title: "tab") },
                    onActivate: { _ in }, onRequestClose: { _ in },
                    onMove: { id, slot in moves.append((id, slot)) })
                .layoutPriority(1)
                Color.clear.frame(width: 300)
            }
            .environment(\.uPaneSharedDragState, shared),
            size: NSSize(width: 900, height: 38))
        defer { window.contentView = nil }

        XCTAssertEqual(AppKitDropProbe.swiftUIDropTargetCount(in: hostView), 0)
        let chips = layers(UPaneTabReorderDropDelegate.self, in: hostView)
        XCTAssertEqual(chips.map(\.delegate.targetTabID), ids)
        let strip = try XCTUnwrap(layers(UPaneTabStripDropDelegate.self, in: hostView).first?.layer)

        // 第一枚拖到第三枚的右半边：落到最后。
        shared.beginSession(tabID: ids[0], groupID: chips[0].delegate.groupID)
        let overLast = point(in: chips[2].layer, x: 0.75, y: 0.5)
        XCTAssertEqual(AppKitDropProbe.drop(in: window, at: overLast, pasteboard: pasteboard(carrying: ids[0]),
                                            expecting: chips[2].layer)?.accepted, true)
        XCTAssertEqual(moves.map(\.0), [ids[0]])
        XCTAssertEqual(moves.map(\.1), [.end])
        XCTAssertNil(shared.draggingTabID)

        // 别的标签条拖来的、落在标签之间的缝里（没有落位）：挪到最后。
        shared.beginSession(tabID: ids[1], groupID: UUID())
        let first = chips[0].layer.convert(chips[0].layer.bounds, to: strip)
        let gap = strip.convert(NSPoint(x: first.maxX + 1, y: strip.bounds.midY), to: nil)
        XCTAssertTrue(AppKitDropProbe.destination(in: window, at: gap, pasteboard: pasteboard(carrying: ids[1])) === strip,
                      "标签之间的缝由标签条的落点接")
        XCTAssertEqual(AppKitDropProbe.drop(in: window, at: gap, pasteboard: pasteboard(carrying: ids[1]))?.accepted,
                       true)
        XCTAssertEqual(moves.map(\.0), [ids[0], ids[1]])
        XCTAssertEqual(moves.last?.1, .end)
    }
}
#endif
