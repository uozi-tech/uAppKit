#if canImport(AppKit)
import AppKit
import XCTest
@testable import UDesignKit

/// AppKit 版下拉、菜单、弹窗、文字与进度条：位置、键盘、收起、自适应。
@MainActor
final class UDNativeOverlayTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        await MainActor.run {
            for window in windows {
                window.childWindows?.forEach { $0.orderOut(nil) }
                window.contentView = NSView()
                window.orderOut(nil)
            }
            windows.removeAll()
        }
    }

    /// 浮层定位要看屏幕，窗口放在屏内但全透明。
    private func makeWindow(width: CGFloat = 600, height: CGFloat = 400) -> NSWindow {
        _ = NSApplication.shared
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let window = NSWindow(contentRect: NSRect(x: visible.minX + 60, y: visible.maxY - height - 60, width: width, height: height),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        window.orderFrontRegardless()
        windows.append(window)
        return window
    }

    private func key(_ code: UInt16, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }

    /// 本地监听只有经 `NSApp.sendEvent` 才触发。
    private func press(_ code: UInt16, in window: NSWindow) { NSApp.sendEvent(key(code, in: window)) }

    private func onScreen(_ view: NSView) -> NSRect { view.window!.convertToScreen(view.convert(view.bounds, to: nil)) }

    private func picker(alignment: UDPanelAlignment = .leading, in window: NSWindow, x: CGFloat = 200,
                        onChange: @escaping (Int) -> Void = { _ in }) -> UDPickerView<Int> {
        let picker = UDPickerView(selection: 1, options: (0..<5).map { ($0, "选项 \($0)") }, menuAlignment: alignment,
                                  accessibilityName: "模板", onChange: onChange)
        picker.frame = NSRect(origin: NSPoint(x: x, y: 300), size: picker.fittingSize)
        window.contentView?.addSubview(picker)
        return picker
    }

    // MARK: - 下拉

    func testMenuAlignsWithTheChosenEdge() throws {
        for alignment in [UDPanelAlignment.leading, .trailing] {
            let window = makeWindow()
            let picker = picker(alignment: alignment, in: window)
            picker.performClick(nil)
            let menu = try XCTUnwrap(window.childWindows?.first).frame.insetBy(dx: UDPanelHost.inset, dy: UDPanelHost.inset)
            let button = onScreen(picker)
            XCTAssertEqual(alignment == .leading ? menu.minX : menu.maxX, alignment == .leading ? button.minX : button.maxX, accuracy: 0.5)
            XCTAssertEqual(menu.maxY, button.minY - 6, accuracy: 0.5)
            XCTAssertEqual(menu.width, 200)
        }
    }

    /// 落影画在面板四周的留白里：留白不够，阴影会在窗口边上被切成一条直边，看着像外面套了个方框。
    /// 离屏渲染画不出图层阴影，这里按阴影的参数算：2.5 倍半径再加偏移才淡完。
    func testMenuShadowFadesOutBeforeThePanelEdge() throws {
        let window = makeWindow()
        picker(in: window).performClick(nil)
        let surface = try XCTUnwrap(window.childWindows?.first?.contentView)
        surface.layoutSubtreeIfNeeded()
        let shadow = try XCTUnwrap(surface.layer?.sublayers?.first { $0.shadowOpacity > 0 })
        XCTAssertEqual(shadow.shadowOpacity, Float(UD.panelShadowOpacity), "深浅色同一档，和 SwiftUI 版一致")
        let fade = shadow.shadowRadius * 2.5
        let reach = shadow.frame.insetBy(dx: -fade, dy: -fade).offsetBy(dx: shadow.shadowOffset.width, dy: shadow.shadowOffset.height)
        XCTAssertTrue(surface.bounds.contains(reach), "阴影 \(reach) 伸出了面板 \(surface.bounds)")
    }

    func testClickTogglesAndKeyboardChooses() {
        var picks: [Int] = []
        let window = makeWindow()
        let picker = picker(in: window) { picks.append($0) }
        picker.performClick(nil)
        XCTAssertEqual(window.childWindows?.count, 1)
        picker.performClick(nil)
        XCTAssertEqual(window.childWindows?.count ?? 0, 0, "再点一下应收起")

        picker.performClick(nil)
        press(125, in: window)   // 先落在当前项
        press(125, in: window)
        press(36, in: window)
        XCTAssertEqual(picks, [2])
        XCTAssertEqual(picker.selection, 2)
        XCTAssertEqual(picker.accessibilityValue() as? String, "选项 2")
        XCTAssertEqual(window.childWindows?.count ?? 0, 0)

        picker.performClick(nil)
        press(125, in: window)
        press(36, in: window)
        XCTAssertEqual(picks, [2], "选当前项不该回调")
        picker.selection = 0
        XCTAssertEqual(picks, [2], "代码赋值不该回调")
    }

    func testEscapeAndLeavingTheWindowCloseTheMenu() {
        let window = makeWindow()
        let picker = picker(in: window)
        picker.performClick(nil)
        press(53, in: window)
        XCTAssertEqual(window.childWindows?.count ?? 0, 0)
        picker.performClick(nil)
        XCTAssertEqual(window.childWindows?.count, 1)
        picker.removeFromSuperview()
        XCTAssertEqual(window.childWindows?.count ?? 0, 0, "按钮没了菜单还挂着")
    }

    func testMenuFollowsTheButton() throws {
        let window = makeWindow()
        let picker = picker(in: window)
        picker.performClick(nil)
        let before = try XCTUnwrap(window.childWindows?.first).frame.minX
        picker.setFrameOrigin(NSPoint(x: 260, y: 300))
        XCTAssertEqual(try XCTUnwrap(window.childWindows?.first).frame.minX, before + 60, accuracy: 0.5)
    }

    /// 展开后才读到的标签、分支要进到开着的菜单里，面板跟着变高。
    func testOpenMenuFollowsItsData() async throws {
        let labels = MenuLabels()
        let window = makeWindow()
        let button = NSView(frame: NSRect(x: 200, y: 300, width: 80, height: 24))
        window.contentView?.addSubview(button)
        let dropdown = UDDropdownMenu { labels.names.map { UDMenuItem(label: $0) {} } }
        dropdown.open(from: button)
        let panel = try XCTUnwrap(window.childWindows?.first)
        let before = panel.frame
        labels.names = ["bug", "feature", "docs"]
        for _ in 0..<50 where panel.frame.height == before.height { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertGreaterThan(panel.frame.height, before.height + 30)
        XCTAssertEqual(panel.frame.maxY, before.maxY, accuracy: 0.5, "贴着按钮的那条边不动")
        dropdown.close()
    }

    func testLongMenuScrollsInsteadOfGrowing() {
        let menu = UDMenuView(head: "模型", items: (0..<100).map { UDMenuItem(label: "项 \($0)") {} })
        XCTAssertLessThan(menu.size().height, UDMenu.defaultMaxHeight + 60)
        XCTAssertLessThan(menu.size(available: 200).height, 201)
        let short = UDMenuView(items: [UDMenuItem(label: "一") {}])
        XCTAssertLessThan(short.size().height, 50)
    }

    // MARK: - 弹窗

    private func form(lines: Int) -> NSView {
        UDDialogStack(rows: (0..<lines).map { UDLabel("第 \($0) 行说明文字，长一点才会在窄窗口里折行 wrap when narrow") })
    }

    private func show(_ modal: UDModalView, in window: NSWindow) -> NSView {
        modal.frame = window.contentView!.bounds
        modal.autoresizingMask = [.width, .height]
        window.contentView!.addSubview(modal)
        window.layoutIfNeeded()
        return modal.subviews[0]
    }

    func testModalCentersAndAdaptsToWindow() {
        let window = makeWindow(width: 800, height: 500)
        let card = show(UDModalView(content: form(lines: 4), width: 520) {}, in: window)
        XCTAssertEqual(card.frame.width, 520, accuracy: 0.5)
        XCTAssertEqual(card.frame.midX, 400, accuracy: 1)
        XCTAssertEqual(card.frame.midY, window.contentView!.bounds.midY, accuracy: 1)
        let height = card.frame.height

        window.setContentSize(NSSize(width: 320, height: 500))
        window.layoutIfNeeded()
        XCTAssertEqual(window.contentView!.frame.width, 320, "弹窗顶住了窗口")
        XCTAssertEqual(card.frame.width, 320 - 48, accuracy: 0.5)
        XCTAssertGreaterThan(card.frame.height, height, "变窄折行后卡片没有变高")
    }

    func testModalTallerThanWindowScrollsInside() throws {
        let window = makeWindow(width: 700, height: 300)
        let content = form(lines: 40)
        let card = show(UDModalView(content: content, width: 520) {}, in: window)
        XCTAssertEqual(card.frame.height, window.contentView!.bounds.height - 48, accuracy: 1)
        XCTAssertGreaterThan(content.frame.height, card.frame.height + 100)
        XCTAssertEqual(try XCTUnwrap(content.enclosingScrollView).contentView.bounds.minY, 0, accuracy: 0.5, "应从顶端开始显示")
    }

    func testEscapeDismissesTopmostModalOnly() {
        var log: [String] = []
        let window = makeWindow()
        _ = show(UDModalView(content: form(lines: 1), width: 300) { log.append("下") }, in: window)
        let top = UDModalView(content: form(lines: 1), width: 300) { log.append("上") }
        _ = show(top, in: window)
        press(53, in: window)
        XCTAssertEqual(log, ["上"])
        top.removeFromSuperview()
        press(53, in: window)
        XCTAssertEqual(log, ["上", "下"])
    }

    /// 弹窗接管键盘：回车按弹窗里的默认按钮，底下的列表收不到；关掉后焦点还回去。
    func testModalTakesKeyboardAndGivesItBack() throws {
        var log: [String] = []
        let window = makeWindow()
        let field = UDTextFieldView()
        field.frame = NSRect(x: 10, y: 10, width: 200, height: 34)
        window.contentView!.addSubview(field)
        field.focus()
        let ok = UDButtonView("好") { log.append("ok") }
        ok.keyEquivalent = "\r"
        let modal = UDModalView(content: UDDialogStack(title: "提示", rows: [], footer: UDDialogStack.footer(buttons: [ok])), width: 300) {}
        _ = show(modal, in: window)
        // 焦点下一轮主循环才交过来，机器忙时一轮可能很久。
        let deadline = Date(timeIntervalSinceNow: 3)
        while window.firstResponder !== modal, Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        XCTAssertTrue(window.firstResponder === modal)
        modal.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, characters: "\r",
                                             charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        XCTAssertEqual(log, ["ok"])
        modal.removeFromSuperview()
        XCTAssertTrue(field.isFocused, "关掉弹窗后焦点没有还给输入框")

        // 内容里有输入框要焦点时，由它拿。
        let inner = UDTextFieldView()
        inner.focus()
        _ = show(UDModalView(content: UDDialogStack(rows: [inner]), width: 300) {}, in: window)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertTrue(inner.isFocused)
    }

    func testBackdropBlocksClicksAndIgnoresTheFirstMoment() throws {
        var dismissals = 0
        let window = makeWindow()
        let below = UDButtonView("底下的按钮")
        below.frame = NSRect(x: 5, y: 5, width: 90, height: 32)
        window.contentView!.addSubview(below)
        let modal = UDModalView(content: form(lines: 1), width: 300) { dismissals += 1 }
        let card = show(modal, in: window)
        XCTAssertTrue(window.contentView!.hitTest(NSPoint(x: 20, y: 20)) === modal, "点穿到了底下")

        func click(_ point: NSPoint) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                             clickCount: 1, pressure: 1))
                let target = window.contentView!.hitTest(point)
                type == .leftMouseDown ? target?.mouseDown(with: event) : target?.mouseUp(with: event)
            }
        }
        try click(NSPoint(x: 10, y: 10))
        XCTAssertEqual(dismissals, 0, "刚弹出时的第二下点击不该关掉它")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: NSEvent.doubleClickInterval + 0.1))
        try click(NSPoint(x: card.frame.midX, y: card.frame.minY + 5))
        XCTAssertEqual(dismissals, 0, "点在卡片上不该关")
        try click(NSPoint(x: 10, y: 10))
        XCTAssertEqual(dismissals, 1)
    }

    func testConfirmButtonsStayWholeWithLongMessage() throws {
        var log: [String] = []
        let window = makeWindow(width: 320, height: 400)
        let modal = UDModalView.confirm(title: "删除分支 feature/a-very-long-branch-name-that-wraps？",
                                        message: String(repeating: "这个操作不能撤销。", count: 12),
                                        onCancel: { log.append("cancel") }, onConfirm: { log.append("confirm") })
        _ = show(modal, in: window)
        func buttons(_ view: NSView) -> [UDButtonView] { (view as? UDButtonView).map { [$0] } ?? view.subviews.flatMap(buttons) }
        let found = buttons(modal)
        XCTAssertEqual(found.count, 2)
        for button in found { XCTAssertEqual(button.frame.width, button.intrinsicContentSize.width, accuracy: 1) }
        found[1].performClick(nil)
        found[0].performClick(nil)
        XCTAssertEqual(log, ["confirm", "cancel"])
    }

    // MARK: - 单选卡片、输入框旁的按钮

    func testRadioCardsWrapAndReportOnlyUserPicks() {
        var picks: [Int] = []
        let long = String(repeating: "先储藏，切换后在新分支上恢复。", count: 4)
        let cards = UDRadioCardsView(selection: 0, options: [(0, "带走改动", long), (1, "留下改动", "以后再恢复")]) { picks.append($0) }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        cards.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(cards)
        let width = cards.widthAnchor.constraint(equalToConstant: 600)
        NSLayoutConstraint.activate([width, cards.topAnchor.constraint(equalTo: container.topAnchor), cards.leadingAnchor.constraint(equalTo: container.leadingAnchor)])
        container.layoutSubtreeIfNeeded()
        let wide = cards.frame.height
        width.constant = 220
        container.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(cards.frame.height, wide + 20, "变窄后说明没有折行")

        cards.selection = 1
        XCTAssertEqual(picks, [])
        func buttons(_ view: NSView) -> [NSButton] { (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons) }
        let found = buttons(cards)
        XCTAssertEqual(found.map { $0.accessibilityValue() as? Int }, [0, 1])
        found[1].performClick(nil)
        XCTAssertEqual(picks, [], "点已选中的不该回调")
        found[0].performClick(nil)
        XCTAssertEqual(picks, [0])
    }

    /// 上有标签、下有错误时，按钮仍和输入框同一行、同高。
    func testTrailingButtonStaysOnTheFieldLine() {
        let field = UDTextFieldView(label: "目录", errorMessage: "这个目录已存在")
        let button = UDButtonView("选择…", style: .secondary, height: 34)
        field.trailingButton = button
        field.frame = NSRect(x: 0, y: 0, width: 300, height: field.fittingSize.height)
        field.layoutSubtreeIfNeeded()
        let box = field.box.convert(field.box.bounds, to: field), frame = button.convert(button.bounds, to: field)
        XCTAssertEqual(frame.midY, box.midY, accuracy: 0.5)
        XCTAssertEqual(frame.height, box.height, accuracy: 0.5)
        XCTAssertEqual(frame.maxX, 300, accuracy: 0.5)
        XCTAssertEqual(box.maxX, frame.minX - 8, accuracy: 0.5)
    }

    // MARK: - 文字与进度

    func testLabelYieldsToButtonInTheSameRow() {
        let label = UDLabel(String(repeating: "/很长的路径", count: 30), style: .code, lines: 1, truncation: .byTruncatingHead, yieldsWidth: true)
        let button = UDButtonView("选择…")
        let row = NSStackView(views: [label, button])
        row.distribution = .fill
        row.frame = NSRect(x: 0, y: 0, width: 300, height: 40)
        row.layoutSubtreeIfNeeded()
        XCTAssertEqual(button.frame.width, button.intrinsicContentSize.width, accuracy: 0.5)
        XCTAssertGreaterThan(label.frame.width, 150)
        let line = label.frame.height
        label.text = "短"
        row.layoutSubtreeIfNeeded()
        XCTAssertEqual(label.stringValue, "短")
        XCTAssertEqual(label.frame.height, line, accuracy: 0.5)
    }

    func testLinearBarReportsClampedProgress() {
        XCTAssertEqual(UDLinearBarView(progress: 1.4).accessibilityValue() as? Double, 1)
        XCTAssertEqual(UDLinearBarView(progress: 0.4).accessibilityValue() as? Double, 0.4)
    }

    func testLongTextWrapsInsteadOfWideningTheModal() {
        let long = String(repeating: "很长的说明文字 a long explanation ", count: 6)
        let labels = [UDLabel(long, style: .note), UDTextFieldView(label: "令牌", errorMessage: long), UDLabel(long)]
        let modal = UDModalView(content: UDDialogStack(rows: labels), width: 440) {}
        modal.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        modal.layoutSubtreeIfNeeded()
        XCTAssertEqual(modal.subviews[0].frame.width, 440, accuracy: 0.5)
    }

    func testLabelKeepsAlignmentAfterTextChanges() throws {
        let label = UDLabel("a")
        label.alignment = .center
        label.text = "b"
        let style = try XCTUnwrap(label.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(style.alignment, .center)
    }

    func testSplitButtonRunsMainActionAndOpensMenuSeparately() throws {
        var presses = 0
        let split = UDSplitButtonView("拉取 ↓3", systemImage: "arrow.down.to.line", menuTitle: "更多") { [UDMenuItem(label: "获取") {}] }
        split.onPress = { presses += 1 }
        let window = makeWindow()
        window.contentView!.addSubview(split)
        split.frame = NSRect(origin: NSPoint(x: 20, y: 60), size: split.fittingSize)
        split.layoutSubtreeIfNeeded()
        XCTAssertEqual(split.frame.height, 26, accuracy: 0.5)
        let buttons = split.subviews[0].subviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.map { $0.accessibilityLabel() }, ["拉取 ↓3", "更多"])
        buttons[0].performClick(nil)
        XCTAssertEqual(presses, 1)
        split.isEnabled = false
        buttons[0].performClick(nil)
        XCTAssertEqual(presses, 1)
        buttons[1].performClick(nil)
        XCTAssertEqual(window.childWindows?.count, 1, "主动作不可用时菜单仍能展开")
        split.removeFromSuperview()
        XCTAssertTrue(window.childWindows?.isEmpty ?? true)
        split.isSpinning = true
        split.isSpinning = false
    }

    func testDropdownPanelFitsContentFollowsHeightAndCloses() throws {
        let window = makeWindow()
        let row = UDPanelActionView("添加仓库…", systemImage: "plus", shortcut: "⌘O")
        let extra = UDPanelActionView("扫描", systemImage: "magnifyingglass")
        let panel = UDDropdownPanel(width: 320) { _ in UDDialogStack.group([UDTextFieldView(), row, extra], spacing: 0) }
        var changes: [Bool] = []
        panel.onOpenChange = { changes.append($0) }
        let trigger = UDDropdownTriggerView("repo", systemImage: "folder", shortcut: "⌘K")
        trigger.onPress = { panel.toggle(from: trigger) }
        window.contentView!.addSubview(trigger)
        trigger.frame = NSRect(origin: NSPoint(x: 20, y: 100), size: trigger.intrinsicContentSize)
        trigger.performClick(nil)
        let child = try XCTUnwrap(window.childWindows?.first)
        XCTAssertEqual(child.frame.width, 320 + UDPanelHost.inset * 2, accuracy: 0.5)
        XCTAssertEqual(row.frame.width, 320, accuracy: 0.5)
        let before = child.frame.height
        extra.isHidden = true
        let deadline = Date(timeIntervalSinceNow: 3)
        while child.frame.height > before - 29, Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        XCTAssertEqual(child.frame.height, before - 30, accuracy: 1, "内容变矮后面板没跟上")
        trigger.performClick(nil)
        XCTAssertFalse(panel.isOpen)
        trigger.performClick(nil)
        trigger.removeFromSuperview()
        XCTAssertFalse(panel.isOpen, "锚点离开窗口后应收起")
        XCTAssertEqual(changes, [true, false, true, false])
    }
}

@MainActor @Observable
private final class MenuLabels {
    var names = ["正在读取…"]
}
#endif
