#if os(macOS)
import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import UAppKitBridge
@testable import UPaneGroups

/// AppKit 版分屏区域：挂载与复用、几何、焦点、拖放分屏、分隔条、空组。
@MainActor
final class UPaneGroupViewTests: XCTestCase {
    private typealias Model = UPaneGroupsModel<TestPayload>
    private typealias Area = UPaneGroupView<TestPayload>
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        await MainActor.run {
            windows.forEach { $0.contentView = nil; $0.orderOut(nil) }
            windows = []
        }
    }

    private final class Marker: NSView {
        let tabID: UUID
        init(_ tabID: UUID) { self.tabID = tabID; super.init(frame: .zero) }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    }

    private func open(_ model: Model, _ title: String) -> UUID { model.openTab { UPaneTab(payload: .scratch, customTitle: title) } }

    private func host(_ area: Area, size: NSSize = NSSize(width: 800, height: 600)) {
        area.onRequestClose = { [model = area.model] tab in
            if let at = model.locateTab(tab.id) { model.closeTab(groupID: at.groupID, index: at.index) }
        }
        area.content = { tab, _ in Marker(tab.id) }
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = area
        windows.append(window)
        settle(area)
    }

    private func settle(_ area: NSView) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        area.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }

    private func marker(_ area: Area, _ id: UUID) -> NSView? { area.panes[id]?.host.subviews.first }

    private func drag(_ area: Area, _ tabID: UUID, to point: NSPoint) -> AppKitDropProbe.DraggingInfo {
        let board = NSPasteboard(name: .init("UPaneGroupViewTests"))
        board.clearContents()
        board.writeObjects([UPaneTabDragPayload.pasteboardItem(tabID: tabID, type: .plainText)])
        return AppKitDropProbe.DraggingInfo(window: area.window!, location: area.convert(point, to: nil), pasteboard: board)
    }

    func testSplittingMovingAndCollapsingKeepTheSameContentViews() throws {
        let model = Model(), a = open(model, "a"), b = open(model, "b"), first = try XCTUnwrap(model.activeGroupID)
        let area = Area(model: model, dragType: .plainText)
        host(area)
        XCTAssertEqual(Set(area.panes.keys), [a, b])
        let views = [a, b].map { marker(area, $0) }
        XCTAssertTrue(area.panes[a]!.host.isHidden)
        model.moveTab(b, toGroup: first, zone: .trailing)
        settle(area)
        XCTAssertEqual(area.groups.count, 2)
        XCTAssertFalse(area.panes[a]!.host.isHidden)
        XCTAssertLessThan(area.panes[a]!.host.frame.maxX, area.panes[b]!.host.frame.minX)
        model.moveTab(b, toGroup: first, zone: .center)
        settle(area)
        XCTAssertEqual(area.groups.count, 1)
        XCTAssertEqual([a, b].map { marker(area, $0) }, views, "换组只改位置，不重建")
        XCTAssertEqual(area.panes[b]!.host.frame, CGRect(x: 0, y: 38, width: 800, height: 562))
        model.closeTab(groupID: first, index: 0)
        settle(area)
        XCTAssertEqual(Set(area.panes.keys), [b])
    }

    func testKeepAlivePolicyLimitsWhatIsMounted() throws {
        for (policy, expected) in [(UPaneGroupsPolicy.KeepAlive.activeTabPerGroup, 2), (.activeGroupOnly, 1), (.allTabs, 3)] {
            let model = Model(policy: .init(keepAlive: policy))
            _ = open(model, "a"); _ = open(model, "b")
            model.splitGroup(try XCTUnwrap(model.activeGroupID))
            _ = open(model, "c")
            let area = Area(model: model, dragType: .plainText)
            host(area)
            XCTAssertEqual(area.panes.count, expected, "\(policy)")
        }
    }

    func testPressingInsideAGroupFocusesItAndFlipsTheGate() throws {
        let model = Model(), a = open(model, "a"), first = try XCTUnwrap(model.activeGroupID)
        model.splitGroup(first)
        let b = open(model, "b")
        let area = Area(model: model, dragType: .plainText, showsActiveGroupRing: true)
        host(area)
        XCTAssertEqual([a, b].map { area.panes[$0]!.gate.isActive }, [false, true])
        let press = NSEvent.mouseEvent(with: .leftMouseDown, location: area.convert(NSPoint(x: 100, y: 300), to: nil), modifierFlags: [], timestamp: 0,
                                       windowNumber: area.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        area.focusGroup(under: press)
        settle(area)
        XCTAssertEqual(model.activeGroupID, first)
        XCTAssertEqual([a, b].map { area.panes[$0]!.gate.isActive }, [true, false])
        XCTAssertTrue(area.groups[first]!.frame.showsRing)
        XCTAssertTrue(area.groups[first]!.chrome.strip.isActiveGroup)
    }

    func testDroppingOnAnEdgeSplitsAndOnTheStripReorders() throws {
        let model = Model(), a = open(model, "a"), b = open(model, "b"), group = try XCTUnwrap(model.activeGroupID)
        let area = Area(model: model, dragType: .plainText)
        host(area)
        let overlay = area.groups[group]!.overlay
        let point = NSPoint(x: 790, y: 300)
        XCTAssertTrue(AppKitDropProbe.destination(in: area.window!, at: area.convert(point, to: nil), pasteboard: drag(area, a, to: point).draggingPasteboard) === overlay,
                      "落点层在最上面，面板内容抢不走")
        area.dragState.beginSession(tabID: a, groupID: group)
        XCTAssertEqual(overlay.draggingUpdated(drag(area, a, to: point)), .move)
        settle(area)
        XCTAssertEqual(overlay.zone, .trailing)
        // 移到标签条上：分屏高亮收掉，改成排序。
        let strip = area.groups[group]!.chrome.strip
        let end = NSPoint(x: strip.slots.last!.frame.maxX - 2, y: 19)
        XCTAssertEqual(overlay.draggingUpdated(drag(area, a, to: end)), .move)
        settle(area)
        XCTAssertNil(overlay.zone)
        XCTAssertTrue(overlay.performDragOperation(drag(area, a, to: end)))
        XCTAssertEqual(model.groups[group]?.tabs.map(\.id), [b, a])
        area.dragState.beginSession(tabID: a, groupID: group)
        XCTAssertTrue(overlay.performDragOperation(drag(area, a, to: point)))
        settle(area)
        XCTAssertEqual(area.groups.count, 2)
        XCTAssertNil(area.dragState.draggingTabID)
    }

    func testForeignDropReportsTheZone() throws {
        let model = Model()
        _ = open(model, "a")
        let area = Area(model: model, dragType: .plainText)
        area.foreignDropTypes = [.fileURL]
        var zones: [PaneDropZone] = []
        area.onForeignDrop = { _, _, zone in zones.append(zone); return true }
        host(area)
        let board = NSPasteboard(name: .init("UPaneGroupViewTests.files"))
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/tmp") as NSURL])
        let info = AppKitDropProbe.DraggingInfo(window: area.window!, location: area.convert(NSPoint(x: 400, y: 320), to: nil), pasteboard: board)
        let overlay = try XCTUnwrap(area.groups.values.first).overlay
        XCTAssertEqual(overlay.draggingEntered(info), .move)
        XCTAssertTrue(overlay.performDragOperation(info))
        XCTAssertEqual(zones, [.center])
    }

    func testSplitterMovesBothSidesAndIsAnAccessibleSlider() throws {
        let model = Model(), a = open(model, "a")
        model.splitGroup(try XCTUnwrap(model.activeGroupID))
        let b = open(model, "b")
        let area = Area(model: model, dragType: .plainText)
        host(area)
        let splitter = try XCTUnwrap(area.splitters.values.first)
        XCTAssertEqual(splitter.accessibilityValue() as? Double, 0.5)
        let before = marker(area, a)
        XCTAssertTrue(splitter.accessibilityPerformDecrement())
        area.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.panes[a]!.host.frame.width / 800, 0.45, accuracy: 0.01, "同一轮就排好，不等下一帧")
        XCTAssertEqual(area.panes[b]!.host.frame.maxX, 800, accuracy: 0.5)
        XCTAssertTrue(marker(area, a) === before)
        XCTAssertGreaterThan(splitter.tracking.readTotalLength(), 700)
    }

    func testEmptyGroupShowsPlaceholderAndCloseButton() throws {
        let model = Model(policy: .init(splitButtonMaxGroups: 2))
        _ = open(model, "a")
        let first = try XCTUnwrap(model.activeGroupID)
        let area = Area(model: model, dragType: .plainText, style: .card, wells: true, splitButtonDirection: .automatic)
        let placeholder = NSView()
        area.emptyGroup = { _ in placeholder }
        host(area)
        let chrome = area.groups[first]!.chrome
        XCTAssertFalse(chrome.splitButton.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(chrome.closeEmptyButton.isHiddenOrHasHiddenAncestor)
        chrome.onSplit()
        settle(area)
        let empty = try XCTUnwrap(area.groups.first { $0.key != first }?.value.chrome)
        XCTAssertGreaterThan(placeholder.frame.width, 300)
        XCTAssertEqual(placeholder.frame.minY, 38)
        XCTAssertFalse(empty.closeEmptyButton.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(empty.splitButton.isHiddenOrHasHiddenAncestor, "到上限不再给拆分")
        empty.onCloseEmpty()
        settle(area)
        XCTAssertEqual(area.groups.count, 1)
    }

    func testFrontTabChangesAreReportedAndNarrowPanesStayInsideTheirRect() throws {
        let model = Model()
        for index in 0..<8 { _ = open(model, "a rather long title \(index)") }
        let group = try XCTUnwrap(model.activeGroupID)
        let area = Area(model: model, dragType: .plainText, style: .cardDivided)
        var changes: [UUID] = []
        area.onActiveTabChanged = { changes.append($0) }
        host(area, size: NSSize(width: 300, height: 200))
        XCTAssertEqual(changes, [], "刚出现不算切换")
        let chrome = area.groups[group]!.chrome
        XCTAssertLessThanOrEqual(chrome.splitButton.convert(chrome.splitButton.bounds, to: area).maxX, 300, "标签再多也不把按钮挤出去")
        XCTAssertGreaterThan(chrome.strip.frame.width, 200)
        model.activateTab(groupID: group, index: 0)
        settle(area)
        XCTAssertEqual(changes, [group])
        XCTAssertEqual(area.panes.values.filter { !$0.host.isHidden }.count, 1)
    }

    /// 窗口没排完时面板会先拿到零或几十点宽的中间尺寸：那时不放内容，有了能用的大小才放，并且铺满。
    func testPaneContentWaitsForUsableSize() {
        let content = NSView(), host = PaneHostView(content)
        XCTAssertNil(content.superview)
        host.setFrameSize(NSSize(width: 20, height: 600))
        XCTAssertNil(content.superview, "中间尺寸就放进去了")
        host.setFrameSize(NSSize(width: 400, height: 300))
        XCTAssertTrue(content.superview === host)
        XCTAssertEqual(content.frame, host.bounds)
        host.setFrameSize(NSSize(width: 500, height: 200))
        XCTAssertEqual(content.frame, host.bounds)
    }

    /// 边框是一张可拉伸的小图，和面板多大无关；没有边框、没有拖放时不留位图。
    func testPaneFrameUsesOneStretchableImage() throws {
        let frame = PaneFrameView(isWell: true, showsActiveRing: true)
        frame.wantsLayer = true
        frame.setFrameSize(NSSize(width: 600, height: 400))
        frame.updateLayer()
        let layer = try XCTUnwrap(frame.layer)
        XCTAssertNotNil(layer.contents)
        XCTAssertLessThan(layer.contentsCenter.width, 0.2, "中间要能拉伸")
        frame.needsDisplay = false
        frame.setFrameSize(NSSize(width: 900, height: 700))
        XCTAssertFalse(frame.needsDisplay, "拉伸时又重画了")

        let plain = PaneFrameView(isWell: false, showsActiveRing: true)
        plain.wantsLayer = true
        plain.setFrameSize(NSSize(width: 600, height: 400))
        plain.updateLayer()
        XCTAssertNil(plain.layer?.contents)
    }
}
#endif
