#if os(macOS)
import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import UAppKitBridge
@testable import UPaneGroups

/// AppKit 版标签条：排版、切换、关闭、拖动排序、滚动、观察。真的拖拽会话要按住鼠标，用替身代替。
@MainActor
final class UTabStripViewTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        await MainActor.run {
            windows.forEach { $0.contentView = nil; $0.orderOut(nil) }
            windows = []
            UTabChipView.inFlight = []
        }
    }

    @Observable @MainActor final class Titles { var names: [UUID: String] = [:] }

    private func strip(_ ids: [UUID], active: UUID? = nil, titles: [String] = [], width: CGFloat = 800, style: UPaneGroupStyle = .titleBar,
                       dragState: UPaneDragState = UPaneDragState()) -> UTabStripView {
        let strip = UTabStripView(stripID: UUID(), dragType: .plainText, style: style, dragState: dragState)
        let names = Dictionary(uniqueKeysWithValues: zip(ids, titles + Array(repeating: "tab", count: max(ids.count - titles.count, 0))))
        strip.descriptor = { UPaneTabDescriptor(title: names[$0] ?? "", icon: .system("doc")) }
        strip.show(ids.map { .init(id: $0) }, activeTabID: active)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView()
        window.contentView = root
        strip.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(strip)
        NSLayoutConstraint.activate([strip.leadingAnchor.constraint(equalTo: root.leadingAnchor), strip.topAnchor.constraint(equalTo: root.topAnchor),
                                     strip.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor)])
        windows.append(window)
        root.layoutSubtreeIfNeeded()
        return strip
    }

    private func event(_ type: NSEvent.EventType, _ point: NSPoint, in view: NSView) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    func testHugsContentAndScrollsActiveTabIntoViewWhenNarrow() {
        let ids = (0..<12).map { _ in UUID() }
        let wide = strip(Array(ids.prefix(3)), active: ids[0])
        XCTAssertEqual(wide.frame.width, wide.intrinsicContentSize.width, accuracy: 0.5)
        XCTAssertLessThan(wide.frame.width, 400)
        XCTAssertEqual(wide.frame.height, 38)

        let narrow = strip(ids, active: ids[10], titles: Array(repeating: "a fairly long tab title", count: 12), width: 400)
        XCTAssertLessThanOrEqual(narrow.frame.width, 400, "放不下时缩到窗口宽、自己滚")
        let chip = narrow.chips[ids[10]]!
        XCTAssertGreaterThan(chip.visibleRect.width, chip.bounds.width - 1, "当前标签一出现就在可见区")
        narrow.show(ids.map { .init(id: $0) }, activeTabID: ids[0])
        narrow.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(narrow.chips[ids[0]]!.visibleRect.width, 1, "换当前标签后滚过去")
    }

    func testPressActivatesAndCloseButtonOnlyRequestsClose() {
        let ids = [UUID(), UUID()]
        for style in [UPaneGroupStyle.titleBar, .card, .classic] {
            let strip = strip(ids, active: ids[0], style: style)
            var activated: [UUID] = [], closed: [UUID] = []
            strip.onActivate = { activated.append($0) }
            strip.onRequestClose = { closed.append($0) }
            let chip = strip.chips[ids[1]]!
            chip.mouseDown(with: event(.leftMouseDown, NSPoint(x: 15, y: 19), in: chip))
            XCTAssertEqual(activated, [ids[1]], "按下就切，不等抬起")
            chip.mouseUp(with: event(.leftMouseUp, NSPoint(x: 15, y: 19), in: chip))
            let close = NSPoint(x: chip.bounds.maxX - 14, y: 19)
            chip.mouseDown(with: event(.leftMouseDown, close, in: chip))
            XCTAssertEqual(activated.count, 1, "按 × 不切换")
            chip.mouseUp(with: event(.leftMouseUp, NSPoint(x: 5, y: 19), in: chip))
            XCTAssertEqual(closed, [], "移开再松手不关")
            chip.mouseDown(with: event(.leftMouseDown, close, in: chip))
            chip.mouseUp(with: event(.leftMouseUp, close, in: chip))
            XCTAssertEqual(closed, [ids[1]])
            XCTAssertFalse(chip.mouseDownCanMoveWindow, "标题栏里按标签不能拖窗口")
        }
    }

    func testDragReordersAfterDeadZoneAndClearsStateWhenItEnds() async throws {
        let ids = [UUID(), UUID(), UUID()]
        let strip = strip(ids, active: ids[0])
        var moves: [(UUID, UPaneReorderSlot)] = [], ended: [Bool] = []
        strip.onMove = { moves.append(($0, $1)) }
        strip.onDragEnded = { _, _, accepted in ended.append(accepted) }
        let chip = strip.chips[ids[0]]!
        var items: [NSDraggingItem] = []
        chip.startSession = { item, _ in items.append(item) }
        chip.mouseDown(with: event(.leftMouseDown, NSPoint(x: 15, y: 19), in: chip))
        chip.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: 18, y: 19), in: chip))
        XCTAssertTrue(items.isEmpty, "手抖不算拖")
        chip.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: 30, y: 19), in: chip))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(strip.dragState.draggingTabID, ids[0])

        let board = NSPasteboard(name: .init("UTabStripViewTests"))
        board.clearContents()
        board.writeObjects([UPaneTabDragPayload.pasteboardItem(tabID: ids[0], type: .plainText)])
        func dragging(at point: NSPoint) -> AppKitDropProbe.DraggingInfo {
            AppKitDropProbe.DraggingInfo(window: strip.window!, location: strip.convert(point, to: nil), pasteboard: board)
        }
        let last = strip.slots[2].frame
        XCTAssertEqual(strip.draggingUpdated(dragging(at: NSPoint(x: last.maxX - 4, y: 19))), .move)
        XCTAssertEqual(strip.dragState.reorderPreview?.slot, .end)
        try await wait { strip.slots.map(\.id) == [ids[1], ids[2], ids[0]] }
        XCTAssertEqual(strip.slots.map(\.id), [ids[1], ids[2], ids[0]], "其他标签让位")
        XCTAssertTrue(chip.isPlaceholder)
        XCTAssertTrue(strip.performDragOperation(dragging(at: NSPoint(x: last.maxX - 4, y: 19))))
        XCTAssertEqual(moves.map(\.0), [ids[0]])
        XCTAssertEqual(moves.first?.1, .end)
        chip.dragEnded(at: .zero, operation: .move)
        XCTAssertNil(strip.dragState.draggingTabID)
        XCTAssertEqual(ended, [true])
        XCTAssertTrue(UTabChipView.inFlight.isEmpty)
        try await wait { !chip.isPlaceholder }
        XCTAssertFalse(chip.isPlaceholder)
    }

    func testTabFromAnotherStripLandsBeforeTheHoveredTab() {
        let shared = UPaneDragState(), ids = [UUID(), UUID()], foreign = UUID()
        let strip = strip(ids, active: ids[0], dragState: shared)
        var moves: [(UUID, UPaneReorderSlot)] = []
        strip.onMove = { moves.append(($0, $1)) }
        let board = NSPasteboard(name: .init("UTabStripViewTests.foreign"))
        board.clearContents()
        board.writeObjects([UPaneTabDragPayload.pasteboardItem(tabID: foreign, type: .plainText)])
        shared.beginSession(tabID: foreign, groupID: UUID())
        let info = AppKitDropProbe.DraggingInfo(window: strip.window!, location: strip.convert(NSPoint(x: strip.slots[1].frame.midX, y: 19), to: nil), pasteboard: board)
        XCTAssertEqual(strip.draggingEntered(info), .move)
        XCTAssertNil(shared.reorderPreview, "别处来的标签不让位")
        XCTAssertTrue(strip.performDragOperation(info))
        XCTAssertEqual(moves.map(\.0), [foreign])
        XCTAssertEqual(moves.first?.1, .before(ids[1]))
    }

    func testTitleChangeResizesOnlyThatTab() async throws {
        let ids = [UUID(), UUID()], titles = Titles()
        titles.names = [ids[0]: "a", ids[1]: "b"]
        let strip = strip(ids, active: ids[0])
        var evaluated: [UUID] = []
        strip.descriptor = { evaluated.append($0); return UPaneTabDescriptor(title: titles.names[$0] ?? "") }
        evaluated = []
        let before = strip.intrinsicContentSize.width, other = strip.chips[ids[0]]!.naturalWidth
        titles.names[ids[1]] = "a much longer title"
        try await wait { strip.intrinsicContentSize.width > before }
        XCTAssertGreaterThan(strip.intrinsicContentSize.width, before + 40)
        XCTAssertEqual(strip.chips[ids[0]]!.naturalWidth, other)
        XCTAssertEqual(strip.chips[ids[1]]!.accessibilityLabel(), "a much longer title")
    }

    func testAccessibilityReadsAsSelectableTabsWithACloseAction() {
        let ids = [UUID(), UUID()]
        let strip = strip(ids, active: ids[1])
        var closed: [UUID] = [], activated: [UUID] = []
        strip.onRequestClose = { closed.append($0) }
        strip.onActivate = { activated.append($0) }
        XCTAssertEqual(ids.map { strip.chips[$0]!.isAccessibilitySelected() }, [false, true])
        XCTAssertTrue(strip.chips[ids[0]]!.accessibilityPerformPress())
        XCTAssertEqual(activated, [ids[0]])
        XCTAssertEqual(strip.chips[ids[0]]!.accessibilityCustomActions()?.first?.handler?(), true)
        XCTAssertEqual(closed, [ids[0]])
    }
}
#endif
