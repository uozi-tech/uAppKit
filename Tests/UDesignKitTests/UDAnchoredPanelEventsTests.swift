#if canImport(AppKit)
import AppKit
import XCTest
@testable import UDesignKit

/// `.anchoredPanel` 打开期间的事件判定：点触发器不算点外关闭（交给触发器 toggle）、
/// 组字中的 ESC 交给输入法、别的窗口的 ESC 不关面板。
@MainActor
final class UDAnchoredPanelEventsTests: XCTestCase {
    private var windows: [NSWindow] = []
    private let inset: CGFloat = 24

    override func tearDown() async throws {
        await MainActor.run {
            for window in windows {
                window.contentView = NSView()
                window.orderOut(nil)
            }
            windows.removeAll()
        }
    }

    private func makeWindow(_ rect: NSRect = NSRect(x: -20_000, y: -20_000, width: 400, height: 300),
                            panel: Bool = false) -> NSWindow {
        _ = NSApplication.shared
        let window: NSWindow = panel
            ? NSPanel(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            : NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(origin: .zero, size: rect.size))
        window.orderFrontRegardless()
        windows.append(window)
        return window
    }

    /// 父窗口里挂一个锚点（= 触发器所在位置），再开一个面板。
    private func makeFixture() -> (parent: NSWindow, anchor: NSView, panel: NSWindow) {
        let parent = makeWindow()
        let anchor = NSView(frame: NSRect(x: 20, y: 200, width: 120, height: 26))
        parent.contentView?.addSubview(anchor)
        let panel = makeWindow(NSRect(x: -19_990, y: -19_900, width: 248, height: 148), panel: true)
        return (parent, anchor, panel)
    }

    private func mouseUp(_ type: NSEvent.EventType = .leftMouseUp, at point: NSPoint, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                           windowNumber: window.windowNumber, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 0)!
    }

    private func escape(in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                         windowNumber: window.windowNumber, context: nil,
                         characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                         isARepeat: false, keyCode: 53)!
    }

    private func decide(_ event: NSEvent, _ s: (parent: NSWindow, anchor: NSView, panel: NSWindow)) -> UDAnchoredPanelEvents.Decision {
        UDAnchoredPanelEvents.decide(event, panel: s.panel, anchor: s.anchor, inset: inset)
    }

    /// 点在触发器上：不收起，交给触发器自己 toggle（否则「关 → 又被 toggle 回开」，面板关不掉）。
    func testClickOnTriggerIsLeftToTheTrigger() {
        let s = makeFixture()
        XCTAssertEqual(decide(mouseUp(at: NSPoint(x: 60, y: 210), in: s.parent), s), .pass)
        // 触发器旁边一点点就是「面板外」。
        XCTAssertEqual(decide(mouseUp(at: NSPoint(x: 160, y: 210), in: s.parent), s), .dismiss)
        XCTAssertEqual(decide(mouseUp(at: NSPoint(x: 60, y: 100), in: s.parent), s), .dismiss)
        // 右键点在触发器上仍算点外（触发器不响应右键）。
        XCTAssertEqual(decide(mouseUp(.rightMouseUp, at: NSPoint(x: 60, y: 210), in: s.parent), s), .dismiss)
    }

    func testClicksInsidePanelContentPassAndInsetDismisses() {
        let s = makeFixture()
        XCTAssertEqual(decide(mouseUp(at: NSPoint(x: 100, y: 70), in: s.panel), s), .pass, "内容区点击放行")
        XCTAssertEqual(decide(mouseUp(at: NSPoint(x: 5, y: 5), in: s.panel), s), .dismiss, "透明留白算面板外")
    }

    func testEscapeDismissesAndIsSwallowed() {
        let s = makeFixture()
        XCTAssertEqual(decide(escape(in: s.parent), s), .dismissAndSwallow)
        XCTAssertEqual(decide(escape(in: s.panel), s), .dismissAndSwallow)
        XCTAssertEqual(decide(escape(in: s.parent, modifiers: .command), s), .pass, "⌘ESC 不算")
    }

    /// 别的窗口里的 ESC 与面板无关：不关、不吞。
    func testEscapeInUnrelatedWindowPasses() {
        let s = makeFixture()
        let other = makeWindow()
        XCTAssertEqual(decide(escape(in: other), s), .pass)
    }

    /// 输入法组字中的 ESC 是取消组字，不收起面板（面板里搜索框打拼音按 ESC 的常见场景）。
    func testEscapeWhileTextIsMarkedGoesToInputMethod() {
        let s = makeFixture()
        let textView = NSTextView(frame: NSRect(x: 30, y: 30, width: 180, height: 24))
        s.panel.contentView?.addSubview(textView)
        s.panel.makeFirstResponder(textView)
        textView.setMarkedText("zh", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(textView.hasMarkedText())

        XCTAssertEqual(decide(escape(in: s.panel), s), .pass)
        textView.unmarkText()
        XCTAssertEqual(decide(escape(in: s.panel), s), .dismissAndSwallow)
    }

    // MARK: - ↑ ↓ ↩

    private func key(_ code: UInt16, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        // 方向键自带 .function / .numericPad，不算修饰键。
        let arrows: NSEvent.ModifierFlags = code == 125 || code == 126 ? [.function, .numericPad] : []
        let chars = code == 36 || code == 76 ? "\r" : "\u{F700}"
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers.union(arrows), timestamp: 0,
                                windowNumber: window.windowNumber, context: nil,
                                characters: chars, charactersIgnoringModifiers: chars,
                                isARepeat: false, keyCode: code)!
    }

    private func nav(_ event: NSEvent, _ s: (parent: NSWindow, anchor: NSView, panel: NSWindow)) -> UDPanelNavigationKey? {
        UDAnchoredPanelEvents.navigationKey(event, panel: s.panel, anchor: s.anchor)
    }

    /// 面板不是 key window 时方向键发往父窗口：父窗口和面板里的 ↑ ↓ ↩ / 小键盘 Enter 都截。
    func testArrowsAndReturnInParentOrPanelAreNavigationKeys() {
        let s = makeFixture()
        XCTAssertEqual(nav(key(126, in: s.parent), s), .up)
        XCTAssertEqual(nav(key(125, in: s.parent), s), .down)
        XCTAssertEqual(nav(key(36, in: s.parent), s), .confirm)
        XCTAssertEqual(nav(key(76, in: s.parent), s), .confirm, "小键盘 Enter")
        XCTAssertEqual(nav(key(125, in: s.panel), s), .down)
    }

    func testModifiedArrowsOtherWindowsAndOtherKeysAreNotNavigation() {
        let s = makeFixture()
        XCTAssertNil(nav(key(125, in: s.parent, modifiers: .command), s), "⌘↓ 不截")
        XCTAssertNil(nav(key(125, in: s.parent, modifiers: .shift), s), "⇧↓（扩选）不截")
        XCTAssertNil(nav(key(36, in: s.parent, modifiers: .option), s))
        XCTAssertNil(nav(key(125, in: makeWindow()), s), "别的窗口的方向键与面板无关")
        XCTAssertNil(nav(escape(in: s.parent), s), "ESC 走 decide 收起，不是导航键")
        XCTAssertNil(nav(key(123, in: s.parent), s), "← → 不截")
    }

    /// 父窗口里的输入框正在组字：↑ ↓ 是选候选、↩ 是上屏，统统交给输入法。
    func testNavigationKeysPassWhileParentFieldIsComposing() {
        let s = makeFixture()
        let textView = NSTextView(frame: NSRect(x: 160, y: 30, width: 180, height: 24))
        s.parent.contentView?.addSubview(textView)
        s.parent.makeFirstResponder(textView)
        textView.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(textView.hasMarkedText())

        XCTAssertNil(nav(key(125, in: s.parent), s))
        XCTAssertNil(nav(key(36, in: s.parent), s))
        XCTAssertNil(nav(key(125, in: s.panel), s), "父窗口组字时面板收到的键也不截")
        textView.unmarkText()
        XCTAssertEqual(nav(key(125, in: s.parent), s), .down)
    }

    /// 不是 NSTextView 的输入（终端视图这类自绘 NSTextInputClient）组字时同样放行，ESC 也是。
    func testCustomTextInputClientCompositionAlsoCounts() {
        let s = makeFixture()
        let terminal = ComposingView(frame: NSRect(x: 160, y: 30, width: 180, height: 24))
        s.parent.contentView?.addSubview(terminal)
        s.parent.makeFirstResponder(terminal)
        XCTAssertNil(nav(key(125, in: s.parent), s))
        XCTAssertEqual(decide(escape(in: s.parent), s), .pass)
        terminal.marked = false
        XCTAssertEqual(nav(key(125, in: s.parent), s), .down)
        XCTAssertEqual(decide(escape(in: s.parent), s), .dismissAndSwallow)
    }

    func testRouteNavigationOnlySwallowsWhatTheContentTakes() {
        let s = makeFixture()
        let router = UDPanelKeyRouter()
        let down = key(125, in: s.parent)
        XCTAssertFalse(UDAnchoredPanelEvents.routeNavigation(down, panel: s.panel, anchor: s.anchor, router: router),
                       "没人登记时放行")
        let owner = NSObject()
        var seen: [UDPanelNavigationKey] = []
        router.register(owner) { seen.append($0); return $0 != .confirm }
        XCTAssertTrue(UDAnchoredPanelEvents.routeNavigation(down, panel: s.panel, anchor: s.anchor, router: router))
        XCTAssertFalse(UDAnchoredPanelEvents.routeNavigation(key(36, in: s.parent), panel: s.panel, anchor: s.anchor,
                                                             router: router), "内容不要的键放行")
        XCTAssertFalse(UDAnchoredPanelEvents.routeNavigation(key(0, in: s.parent), panel: s.panel, anchor: s.anchor,
                                                             router: router))
        XCTAssertEqual(seen, [.down, .confirm])

        router.unregister(NSObject())
        XCTAssertTrue(router.hasHandler, "别人撤不掉")
        router.unregister(owner)
        XCTAssertFalse(router.hasHandler)
    }

    func testOtherKeysPass() {
        let s = makeFixture()
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                   windowNumber: s.panel.windowNumber, context: nil,
                                   characters: "a", charactersIgnoringModifiers: "a",
                                   isARepeat: false, keyCode: 0)!
        XCTAssertEqual(decide(key, s), .pass)
    }
}

/// 自绘输入（终端视图）：只实现组字相关的那几个方法。
private final class ComposingView: NSView, @preconcurrency NSTextInputClient {
    var marked = true
    override var acceptsFirstResponder: Bool { true }
    func hasMarkedText() -> Bool { marked }
    func insertText(_ string: Any, replacementRange: NSRange) {}
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {}
    func unmarkText() { marked = false }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { marked ? NSRange(location: 0, length: 1) : NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
    func characterIndex(for point: NSPoint) -> Int { 0 }
}
#endif
