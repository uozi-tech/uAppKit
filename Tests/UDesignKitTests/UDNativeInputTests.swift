#if canImport(AppKit)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// AppKit 版输入框（`UDTextFieldView` / `UDSearchFieldView` / `UDTextAreaView`）：
/// 输入法组字、文字同步、焦点、回车与 esc、自适应。
@MainActor
final class UDNativeInputTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        await MainActor.run {
            for window in windows {
                window.contentView = NSView()
                window.orderOut(nil)
            }
            windows.removeAll()
        }
    }

    // MARK: - 工具

    private func host(_ views: [NSView], width: CGFloat = 320) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: 400),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
        window.contentView = content
        var top = content.topAnchor
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
                view.topAnchor.constraint(equalTo: top, constant: 10),
            ])
            top = view.bottomAnchor
        }
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        windows.append(window)
        return window
    }

    private func editor(of window: NSWindow) throws -> NSTextView {
        try XCTUnwrap(window.firstResponder as? NSTextView, "没有进入编辑态")
    }

    private let anywhere = NSRange(location: NSNotFound, length: 0)

    private func compose(_ pinyin: String, in editor: NSTextView) {
        editor.setMarkedText(pinyin, selectedRange: NSRange(location: (pinyin as NSString).length, length: 0),
                             replacementRange: anywhere)
    }

    private func press(_ characters: String, code: UInt16, in window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        window.firstResponder?.keyDown(with: event)
    }

    // MARK: - 中文输入法

    /// 组字期间不回调；这时外面把旧值写回来（`UDObservation` 重跑就会）也不能打断组字。
    func testCompositionReportsOnlyTheCommittedText() throws {
        func check(_ name: String, _ view: UDInputView, text: @escaping () -> String, setText: (String) -> Void,
                   changes: () -> [String]) throws {
            let window = host([view])
            view.focus()
            let editor = try editor(of: window)
            compose("ni'hao", in: editor)
            XCTAssertEqual(changes(), [], "\(name)：组字中就回调了")
            setText(text())
            XCTAssertTrue(editor.hasMarkedText(), "\(name)：写回旧值打断了组字")
            editor.insertText("你好", replacementRange: anywhere)
            XCTAssertEqual(changes(), ["你好"], name)
            XCTAssertEqual(text(), "你好", name)
        }
        var log: [String] = []
        let field = UDTextFieldView { log.append($0) }
        try check("单行", field, text: { field.text }, setText: { field.text = $0 }, changes: { log })
        log = []
        let search = UDSearchFieldView { log.append($0) }
        try check("搜索", search, text: { search.text }, setText: { search.text = $0 }, changes: { log })
        log = []
        let area = UDTextAreaView { log.append($0) }
        try check("多行", area, text: { area.text }, setText: { area.text = $0 }, changes: { log })
    }

    /// 组字到一半点到别处：已打的字母落定，要报出来，不能框里有字而外面不知道。
    func testLeavingDuringCompositionKeepsBothSidesInSync() throws {
        var changes: [String] = []
        let field = UDTextFieldView { changes.append($0) }
        let window = host([field])
        field.focus()
        compose("ni", in: try editor(of: window))
        window.makeFirstResponder(nil)
        XCTAssertEqual(field.text, (field.responder as? NSTextField)?.stringValue)
        XCTAssertEqual(changes.last ?? "", field.text)
    }

    // MARK: - 文字同步

    func testSettingTextFromCodeDoesNotReportAndKeepsCaret() throws {
        var changes: [String] = []
        let field = UDTextFieldView(text: "abc") { changes.append($0) }
        let window = host([field])
        field.focus()
        let editor = try editor(of: window)
        editor.selectedRange = NSRange(location: 1, length: 0)
        field.text = "abcdef"
        XCTAssertEqual(editor.string, "abcdef")
        XCTAssertEqual(editor.selectedRange.location, 1)
        XCTAssertEqual(changes, [])
        editor.insertText("X", replacementRange: anywhere)
        XCTAssertEqual(changes, ["aXbcdef"])
    }

    // MARK: - 焦点

    func testFocusBeforeEnteringWindowIsAppliedLater() {
        var focusLog: [Bool] = []
        let field = UDTextFieldView()
        field.onFocusChange = { focusLog.append($0) }
        field.focus()
        XCTAssertFalse(field.isFocused)
        let window = host([field])
        XCTAssertTrue(field.isFocused)
        window.makeFirstResponder(nil)
        XCTAssertFalse(field.isFocused)
        XCTAssertEqual(focusLog, [true, false])
    }

    func testMovingBetweenFieldsUpdatesBoth() {
        let first = UDTextFieldView(), second = UDTextAreaView(), third = UDSearchFieldView()
        _ = host([first, second, third])
        first.focus()
        XCTAssertEqual([first, second, third].map(\.isFocused), [true, false, false])
        second.focus()
        XCTAssertEqual([first, second, third].map(\.isFocused), [false, true, false])
        third.focus()
        XCTAssertEqual([first, second, third].map(\.isFocused), [false, false, true])
    }

    func testDisabledFieldDoesNotTakeFocus() {
        let field = UDTextFieldView()
        field.isEnabled = false
        _ = host([field])
        field.focus()
        XCTAssertFalse(field.isFocused)
    }

    func testRevealKeepsTextFocusAndCaret() throws {
        let field = UDTextFieldView(label: "密码", text: "s3cret", isSecure: true, revealable: true)
        let window = host([field])
        XCTAssertTrue(field.responder is NSSecureTextField)
        field.focus()
        try editor(of: window).selectedRange = NSRange(location: 2, length: 0)
        let eye = try XCTUnwrap(field.box.subviews.compactMap { $0 as? NSButton }.first)
        eye.performClick(nil)
        XCTAssertFalse(field.responder is NSSecureTextField)
        XCTAssertEqual(field.text, "s3cret")
        XCTAssertTrue(field.isFocused)
        XCTAssertEqual(try editor(of: window).selectedRange.location, 2)
        eye.performClick(nil)
        XCTAssertTrue(field.responder is NSSecureTextField)
        XCTAssertTrue(field.isFocused)
    }

    func testTabFollowsGivenOrderAndSurvivesReveal() throws {
        let name = UDTextFieldView(), password = UDTextFieldView(text: "x", isSecure: true, revealable: true)
        let off = UDTextFieldView(), last = UDSearchFieldView()
        off.isEnabled = false
        // 摆放顺序和 Tab 顺序故意不同。
        let window = host([last, password, off, name])
        UDKeyLoop.connect([name, password, off, last])
        func tab(back: Bool = false) throws {
            let editor = try editor(of: window)
            editor.doCommand(by: back ? #selector(NSResponder.insertBacktab(_:)) : #selector(NSResponder.insertTab(_:)))
        }
        name.focus()
        try tab()
        XCTAssertTrue(password.isFocused)
        try XCTUnwrap(password.box.subviews.compactMap { $0 as? NSButton }.first).performClick(nil)
        try tab()
        XCTAssertTrue(last.isFocused, "禁用的输入框应跳过，显隐切换后顺序也不该断")
        try tab()
        XCTAssertTrue(name.isFocused, "首尾没有相接")
        try tab(back: true)
        XCTAssertTrue(last.isFocused)
    }

    // MARK: - 回车与 esc

    func testReturnAndEscapeCallHandlersAndKeepFocus() throws {
        var log: [String] = []
        let field = UDTextFieldView(text: "a")
        field.onSubmit = { log.append("submit") }
        field.onCancel = { log.append("cancel") }
        let window = host([field])
        field.focus()
        try press("\r", code: 36, in: window)
        try press("\u{1b}", code: 53, in: window)
        XCTAssertEqual(log, ["submit", "cancel"])
        XCTAssertTrue(field.isFocused)
    }

    /// 对话框里在输入框按回车 / esc，要能触发「保存」「取消」按钮。
    func testUnhandledReturnAndEscapeReachTheButtons() throws {
        var log: [String] = []
        let field = UDTextFieldView(text: "a")
        let save = UDButtonView("保存") { log.append("save") }
        save.keyEquivalent = "\r"
        let cancel = UDButtonView("取消", style: .secondary) { log.append("cancel") }
        cancel.keyEquivalent = "\u{1b}"
        let window = host([field, save, cancel])
        field.focus()
        try press("\r", code: 36, in: window)
        try press("\u{1b}", code: 53, in: window)
        XCTAssertEqual(log, ["save", "cancel"])

        save.isEnabled = false
        cancel.isHidden = true
        try press("\r", code: 36, in: window)
        try press("\u{1b}", code: 53, in: window)
        XCTAssertEqual(log, ["save", "cancel"], "禁用或隐藏的按钮不该被按下")
    }

    // MARK: - 尺寸与自适应

    func testSizesMatchSwiftUIVersions() {
        func height(_ view: some View) -> CGFloat {
            NSHostingController(rootView: view.frame(width: 300)).sizeThatFits(in: CGSize(width: 300, height: 1000)).height
        }
        let native: [(String, NSView, CGFloat)] = [
            ("单行", UDTextFieldView(placeholder: "x"), height(UDTextField(placeholder: "x", text: .constant("")))),
            ("带标签和错误", UDTextFieldView(label: "主机", errorMessage: "不能为空"),
             height(UDTextField(label: "主机", placeholder: "", text: .constant(""), errorMessage: "不能为空"))),
            ("搜索", UDSearchFieldView(), height(UDSearchField(text: .constant("")))),
        ]
        for (name, view, expected) in native {
            _ = host([view])
            XCTAssertEqual(view.frame.height, expected, accuracy: 1.5, name)
        }
    }

    func testFieldsFollowWindowWidthAndNeverBlockShrinking() {
        let long = String(repeating: "很长的内容 long content ", count: 20)
        let views: [UDInputView] = [
            UDTextFieldView(label: long, placeholder: long, text: long, errorMessage: long),
            UDTextFieldView(text: long, isSecure: true, revealable: true),
            UDSearchFieldView(text: long),
            UDTextAreaView(label: long, text: long),
        ]
        let window = host(views, width: 900)
        XCTAssertEqual(views.map(\.frame.width), [880, 880, 880, 880])
        let captionHeight = views[0].frame.height
        window.setContentSize(NSSize(width: 260, height: 400))
        window.layoutIfNeeded()
        XCTAssertEqual(window.contentView?.frame.width ?? 0, 260, accuracy: 1, "窗口被顶住了")
        for view in views {
            XCTAssertEqual(view.frame.width, 240, accuracy: 1)
            for child in view.box.subviews where !child.isHidden {
                XCTAssertTrue(view.box.bounds.insetBy(dx: -3, dy: -3).contains(child.frame), "\(type(of: child)) 越界：\(child.frame)")
            }
        }
        XCTAssertGreaterThan(views[0].frame.height, captionHeight + 20, "标签和错误文案变窄后没有折行")
    }

    func testSearchDropsHotkeyChipWhenNarrow() {
        let search = UDSearchFieldView()
        let window = host([search], width: 320)
        let chip = search.box.subviews.last { String(describing: type(of: $0)) == "UDHotkeyChip" }
        XCTAssertEqual(chip?.isHidden, false)
        window.setContentSize(NSSize(width: 130, height: 400))
        window.layoutIfNeeded()
        XCTAssertEqual(chip?.isHidden, true)
    }

    func testTextAreaGrowsWithContentAndWidthThenScrolls() throws {
        let area = UDTextAreaView(minHeight: 60, maxHeight: 160)
        let window = host([area], width: 320)
        func height() -> CGFloat {
            window.layoutIfNeeded()
            return area.frame.height
        }
        XCTAssertEqual(height(), 60)
        area.text = (1...6).map { "第 \($0) 行" }.joined(separator: "\n")
        let six = height()
        XCTAssertGreaterThan(six, 100)
        XCTAssertLessThan(six, 160)
        area.text = String(repeating: "一行\n", count: 200)
        XCTAssertEqual(height(), 160)
        area.text = String(repeating: "会折行的文字", count: 10)
        let wide = height()
        window.setContentSize(NSSize(width: 170, height: 400))
        window.layoutIfNeeded()
        XCTAssertGreaterThan(height(), wide, "变窄后多折出来的行没有撑高")
    }

    func testPlaceholderHidesAsSoonAsCompositionStarts() throws {
        let area = UDTextAreaView(placeholder: "备注")
        let window = host([area])
        let placeholder = try XCTUnwrap(area.box.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertFalse(placeholder.isHidden)
        area.focus()
        compose("bei", in: try editor(of: window))
        XCTAssertTrue(placeholder.isHidden, "拼音和占位叠在一起")
    }

    func testRightToLeftMovesRevealButtonToTheLeft() throws {
        let field = UDTextFieldView(isSecure: true, revealable: true)
        field.userInterfaceLayoutDirection = .rightToLeft
        _ = host([field])
        let eye = try XCTUnwrap(field.box.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertLessThan(eye.frame.maxX, field.box.bounds.midX)
    }

    // MARK: - 辅助功能

    func testFieldsAreNamedByLabelThenPlaceholder() {
        XCTAssertEqual(UDTextFieldView(label: "主机", placeholder: "user@host").responder?.accessibilityLabel(), "主机")
        XCTAssertEqual(UDTextFieldView(placeholder: "user@host").responder?.accessibilityLabel(), "user@host")
        XCTAssertEqual(UDSearchFieldView(placeholder: "搜分支").responder?.accessibilityLabel(), "搜分支")
        XCTAssertEqual(UDTextAreaView(label: "备注").responder?.accessibilityLabel(), "备注")
        let field = UDTextFieldView(label: "旧")
        field.label = "新"
        XCTAssertEqual(field.responder?.accessibilityLabel(), "新")
    }
}
#endif
