#if canImport(AppKit)
import AppKit
import XCTest
@testable import UDesignKit

/// AppKit 版设置页组件、徽标、侧栏行：窄了折行、控件保持完整，藏起来的行不占位。
@MainActor
final class UDNativeSettingsTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        await MainActor.run {
            windows.forEach { $0.contentView = NSView(); $0.orderOut(nil) }
            windows.removeAll()
        }
    }

    private func host(_ view: NSView, width: CGFloat, height: CGFloat = 600) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        window.contentView = content
        content.embed(view)
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        windows.append(window)
        return window
    }

    private func resize(_ window: NSWindow, _ width: CGFloat) {
        window.setContentSize(NSSize(width: width, height: 600))
        window.layoutIfNeeded()
    }

    private static let long = "关闭后，未被跟踪的新文件会留在工作区；a longer explanation that needs to wrap when the page gets narrow，仍要读得全。"

    func testPageKeepsColumnWidthThenShrinksAndWraps() {
        let toggle = UDToggleView()
        let picker = UDPickerView(selection: 0, options: [(0, "跟随系统")])
        let row = UDSettingsRowView("登录时启动", hint: Self.long, trailing: toggle)
        let group = UDSettingsGroupView(title: "启动", rows: [row, UDSettingsRowView("外观", icon: "paintbrush", trailing: picker)], footer: Self.long)
        let window = host(UDSettingsPageView(title: "通用", subtitle: "启动与更新", sections: [group]), width: 1000)
        XCTAssertEqual(group.frame.width, 640, accuracy: 0.5)
        let wide = row.frame.height

        resize(window, 360)
        XCTAssertEqual(window.contentView!.frame.width, 360, "长说明顶住了窗口")
        XCTAssertEqual(group.frame.width, 360 - 64, accuracy: 0.5)
        XCTAssertGreaterThan(row.frame.height, wide + 15, "变窄后说明没有折行")
        XCTAssertEqual(toggle.frame.size, NSSize(width: 40, height: 24))
        XCTAssertEqual(picker.frame.width, picker.intrinsicContentSize.width, accuracy: 1)
        XCTAssertEqual(toggle.accessibilityLabel(), "登录时启动", "没名字的控件应借行标题")

        resize(window, 1000)
        XCTAssertEqual(row.frame.height, wide, accuracy: 0.5)
    }

    func testRowsKeepPaddingAroundWrappedText() {
        let row = UDSettingsRowView("标题", hint: Self.long, trailing: UDToggleView())
        _ = host(UDDialogStack.group([row, UDDialogStack.spacer()]), width: 420)
        let labels = row.subviews.compactMap { $0 as? UDLabel }
        XCTAssertGreaterThanOrEqual(labels[0].frame.minY, UDSettingsMetrics.rowPadding - 0.5)
        XCTAssertLessThanOrEqual(labels[1].frame.maxY, row.bounds.height - UDSettingsMetrics.rowPadding + 0.5)
        XCTAssertGreaterThanOrEqual(labels[1].frame.height, 34, "说明没有折行")
        XCTAssertGreaterThanOrEqual(labels[1].frame.minY - labels[0].frame.maxY, UDSettingsMetrics.textGap - 0.5)
    }

    /// 控件换了文字、藏起来，说明变长变短，行都要跟上。
    func testRowFollowsItsControlAndText() {
        let button = UDButtonView("好", style: .secondary)
        let row = UDSettingsRowView("标题", hint: "短", trailing: button)
        let window = host(UDDialogStack.group([row, UDDialogStack.spacer()]), width: 420)
        let label = row.subviews.compactMap { $0 as? UDLabel }[1]
        func edges() -> NSRect { label.alignmentRect(forFrame: label.frame) }
        let textWidth = label.frame.width
        XCTAssertEqual(edges().maxX + 16, button.frame.minX, accuracy: 1)
        button.title = "一个长得多的按钮标题"
        window.layoutIfNeeded()
        XCTAssertLessThan(label.frame.width, textWidth - 40, "按钮变宽后文字没有让位")
        XCTAssertEqual(edges().maxX + 16, button.frame.minX, accuracy: 1)
        button.isHidden = true
        window.layoutIfNeeded()
        XCTAssertEqual(edges().maxX, row.bounds.width - UDSettingsMetrics.rowInset, accuracy: 1, "控件藏起来后文字没有占满")
        let short = row.frame.height
        row.hint = Self.long + Self.long
        window.layoutIfNeeded()
        XCTAssertGreaterThan(row.frame.height, short + 30)
        row.hint = nil
        window.layoutIfNeeded()
        XCTAssertEqual(row.frame.height, 44, accuracy: 0.5)
    }

    /// 按文字自己的大小摆的标签不能被截成「…」，左边和用约束排时对齐。
    func testLabelsPlacedAtNaturalSizeShowAllText() {
        for lines in [0, 1] {
            let label = UDLabel("nas", lines: lines), pinned = UDLabel("nas", lines: lines)
            _ = host(UDDialogStack.group([UDDialogStack.row([pinned, UDDialogStack.spacer()]), UDDialogStack.spacer()]), width: 300)
            label.place(NSRect(origin: .zero, size: label.naturalSize))
            XCTAssertEqual(label.frame.minX, pinned.frame.minX, accuracy: 0.5)
            XCTAssertEqual(label.frame.width, pinned.frame.width, accuracy: 1)
            XCTAssertEqual(label.cell?.expansionFrame(withFrame: label.bounds, in: label), .zero, "文字被截断了")
        }
    }

    /// 从右到左的界面左右对调，边距不变。
    func testRowMirrorsForRightToLeft() {
        let toggle = UDToggleView()
        let row = UDSettingsRowView("标题", hint: Self.long, icon: "paintbrush", trailing: toggle)
        row.userInterfaceLayoutDirection = .rightToLeft
        _ = host(UDDialogStack.group([row, UDDialogStack.spacer()]), width: 420)
        let label = row.subviews.compactMap { $0 as? UDLabel }[0]
        XCTAssertEqual(toggle.frame.minX, UDSettingsMetrics.rowInset, accuracy: 0.5)
        XCTAssertEqual(label.alignmentRect(forFrame: label.frame).minX, toggle.frame.maxX + 12, accuracy: 1)
        XCTAssertEqual(label.alignmentRect(forFrame: label.frame).maxX, 420 - UDSettingsMetrics.rowInset - 32, accuracy: 1)
    }

    /// 能伸缩的控件占满文字剩下的宽，文字不折行。
    func testFlexibleControlFillsTheRest() {
        let field = UDDialogStack.spacer()
        let row = UDSettingsRowView("标题", trailing: field)
        _ = host(UDDialogStack.group([row, UDDialogStack.spacer()]), width: 420)
        let label = row.subviews.compactMap { $0 as? UDLabel }[0]
        XCTAssertGreaterThan(field.frame.width, 300)
        XCTAssertLessThan(label.frame.height, 20)
        XCTAssertGreaterThan(label.frame.width, 20)
    }

    /// 能伸缩的控件外面定了宽，就按那个宽靠右摆，不拉满。
    func testFlexibleControlKeepsAGivenWidth() {
        let slider = UDSliderView(value: 0.3, in: 0...1)
        slider.widthAnchor.constraint(equalToConstant: 150).isActive = true
        let box = UDDialogStack.row([slider, UDLabel("60 s", lines: 1)], spacing: 12), row = UDSettingsRowView("保活间隔", trailing: box)
        box.setContentHuggingPriority(.init(1), for: .horizontal)
        let window = host(UDSettingsPageView(sections: [UDSettingsGroupView(rows: [row])]), width: 700)
        XCTAssertEqual(slider.frame.width, 150, accuracy: 0.5)
        XCTAssertEqual(box.convert(box.bounds, to: row).maxX, row.bounds.width - UDSettingsMetrics.rowInset, accuracy: 1)
        resize(window, 400)
        XCTAssertEqual(slider.frame.width, 150, accuracy: 0.5)
    }

    /// 控件只是「最好这么宽」时先让它变窄，标题不折行；再窄就不让了。
    func testControlGivesWayBeforeTheTitleWraps() {
        let field = UDTextFieldView(placeholder: "地址")
        let wide = field.widthAnchor.constraint(equalToConstant: 360)
        wide.priority = .init(240)
        NSLayoutConstraint.activate([wide, field.widthAnchor.constraint(greaterThanOrEqualToConstant: 160)])
        let row = UDSettingsRowView("Base URL", trailing: field)
        let window = host(UDSettingsPageView(sections: [UDSettingsGroupView(rows: [row])]), width: 480)
        let label = row.subviews.compactMap { $0 as? UDLabel }[0]
        XCTAssertLessThan(label.frame.height, 20, "标题折行了")
        XCTAssertLessThan(field.frame.width, 360)
        XCTAssertGreaterThan(field.frame.width, 280)
        resize(window, 800)
        XCTAssertEqual(field.frame.width, 360, accuracy: 1)
        resize(window, 280)
        XCTAssertGreaterThanOrEqual(field.frame.width, 159)
    }

    /// 整页直接摆位置：打开设置页的时间曾经大半花在建约束上，加回去就又慢了。
    func testPageAddsNoConstraintsOfItsOwn() {
        let page = UDSettingsPageView(title: "通用", subtitle: "说明", sections: [
            UDSettingsGroupView(title: "启动", rows: [UDSettingsRowView("标题", hint: Self.long, icon: "paintbrush", trailing: UDToggleView())], footer: "脚注"),
        ])
        _ = host(page, width: 420)
        func walk(_ view: NSView) -> [NSLayoutConstraint] { view.constraints + view.subviews.flatMap(walk) }
        let own = page.subviews.flatMap(walk).filter { type(of: $0) == NSLayoutConstraint.self }
        XCTAssertEqual(own, [])
    }

    /// 页面里放了自己用约束排的视图：按它的高度摆，它变高变矮时后面的跟着动。
    func testPageFollowsConstraintBasedContent() {
        let field = UDTextFieldView(label: "名称"), next = UDSettingsRowView("后面一行")
        let box = NSView(), height = box.heightAnchor.constraint(equalToConstant: 30)
        height.isActive = true
        let group = UDSettingsGroupView(rows: [UDSettingsBlockView(field), box, next])
        let window = host(UDSettingsPageView(sections: [group]), width: 600)
        func top(_ view: NSView) -> CGFloat { view.convert(view.bounds, to: group).minY }
        XCTAssertGreaterThan(field.frame.width, 400)
        let before = top(next)
        XCTAssertGreaterThanOrEqual(before, field.frame.height + 20 + 30)
        height.constant = 80
        window.layoutIfNeeded()
        XCTAssertEqual(top(next), before + 50, accuracy: 1)
        field.errorMessage = "名称不能为空"
        window.layoutIfNeeded()
        XCTAssertGreaterThan(top(next), before + 60)
    }

    func testHiddenRowsTakeNoSpaceAndEmptyGroupsHideTheCard() {
        let first = UDSettingsRowView("一"), second = UDSettingsRowView("二")
        let group = UDSettingsGroupView(rows: [first, second])
        let container = UDDialogStack.group([group])
        let window = host(UDDialogStack.group([container, UDDialogStack.spacer()]), width: 500)
        let both = group.frame.height
        second.isHidden = true
        window.layoutIfNeeded()
        XCTAssertEqual(group.frame.height, both - 44, accuracy: 1)
        first.isHidden = true
        window.layoutIfNeeded()
        XCTAssertLessThan(group.frame.height, 10, "行都藏了还画着空卡片")
        group.setRows([UDSettingsEmptyRowView(symbol: "key", text: "还没有密钥")])
        window.layoutIfNeeded()
        XCTAssertGreaterThan(group.frame.height, 70)
    }

    func testListRowTruncatesTextBeforeButtons() {
        let button = UDButtonView("显示二维码", style: .secondary, height: 28)
        let more = UDMoreButtonView(help: "更多") { [] }
        let status = UDSettingsStatusView(symbol: nil, tone: .success, text: "已连接")
        let row = UDSettingsListRowView(icon: .symbol("laptopcomputer"), tint: .systemBlue, title: Self.long, subtitle: Self.long,
                                        subtitleStyle: .monospaced, trailing: [status, button, more])
        _ = host(UDDialogStack.group([row, UDDialogStack.spacer()]), width: 420)
        XCTAssertEqual(row.frame.width, 420, accuracy: 0.5)
        XCTAssertEqual(button.frame.width, button.intrinsicContentSize.width, accuracy: 0.5)
        XCTAssertEqual(more.frame.width, 28, accuracy: 0.5)
        XCTAssertGreaterThan(status.frame.width, 40)
        XCTAssertEqual(more.accessibilityLabel(), "更多")
    }

    func testNumberFieldReportsInRangeClampsOnCommitAndIgnoresCode() throws {
        var changes: [Int] = []
        let field = UDNumberFieldView(value: 10, in: 1...100, suffix: "天") { changes.append($0) }
        let window = host(UDDialogStack.group([UDDialogStack.row([field, UDDialogStack.spacer()]), UDDialogStack.spacer()]), width: 300)
        field.value = 20
        XCTAssertEqual(changes, [])
        field.focus()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(editor.string, "20")
        editor.selectAll(nil)
        editor.insertText("50", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(changes.last, 50)
        editor.insertText("0", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(field.value, 50, "越界的先不生效")
        window.makeFirstResponder(nil)
        XCTAssertEqual(field.value, 100)
        XCTAssertEqual((field.responder as? NSTextField)?.stringValue, "100")
        XCTAssertEqual(changes.last, 100)
    }

    func testBadgesSizeToTextAndCountsNeverShrink() {
        XCTAssertEqual(UDBadgeView(count: 3).intrinsicContentSize, NSSize(width: 18, height: 18))
        XCTAssertGreaterThan(UDBadgeView(count: 12345).intrinsicContentSize.width, 30)
        XCTAssertEqual(UDBadgeView(key: "esc").intrinsicContentSize.height, 20)
        let chip = UDBadgeView(chip: "一个很长很长很长的分组名字", tint: .systemOrange), count = UDBadgeView(count: 128)
        let row = UDDialogStack.row([chip, count])
        row.frame = NSRect(x: 0, y: 0, width: 90, height: 24)
        row.layoutSubtreeIfNeeded()
        XCTAssertEqual(count.frame.width, count.intrinsicContentSize.width, accuracy: 0.5)
        XCTAssertLessThan(chip.frame.width, chip.intrinsicContentSize.width)
    }

    func testTextAreaFooterSharesTheBoxAndAddsItsHeight() {
        let plain = UDTextAreaView(minHeight: 56, maxHeight: 140), area = UDTextAreaView(minHeight: 56, maxHeight: 140)
        let tool = UDIconButtonView(systemImage: "gearshape", side: 24), extra = UDIconButtonView(systemImage: "plus", side: 24)
        extra.isHidden = true
        area.footer = UDDialogStack.group([UDDialogStack.row([tool, UDDialogStack.spacer()]), UDDialogStack.row([extra, UDDialogStack.spacer()])], spacing: 0)
        let window = host(UDDialogStack.group([plain, area, UDDialogStack.spacer()]), width: 300)
        XCTAssertEqual(plain.frame.height, 56, accuracy: 0.5)
        XCTAssertEqual(area.frame.height, 56 + 24, accuracy: 0.5)
        area.text = String(repeating: "一行\n", count: 30)
        window.layoutIfNeeded()
        XCTAssertEqual(area.frame.height, 140 + 24, accuracy: 0.5)
        extra.isHidden = false
        extra.superview?.isHidden = false
        area.footerChanged()
        window.layoutIfNeeded()
        XCTAssertEqual(area.frame.height, 140 + 48, accuracy: 0.5)
        let text = (area.responder as? NSTextView)!.enclosingScrollView!
        XCTAssertFalse(text.convert(text.bounds, to: area).intersects(tool.convert(tool.bounds, to: area)), "文字盖住了工具条")
    }

    func testSearchFieldHeightAndIconSize() {
        let search = UDSearchFieldView(height: 26), standard = UDSearchFieldView()
        _ = host(UDDialogStack.group([search, standard, UDDialogStack.spacer()]), width: 240)
        XCTAssertEqual(search.frame.height, 26, accuracy: 0.5)
        XCTAssertEqual(standard.frame.height, 32, accuracy: 0.5)
        let icon = UDIconRefImageView(.sf("folder"), size: 14)
        XCTAssertEqual(icon.intrinsicContentSize, NSSize(width: 14, height: 14))
        icon.size = 18
        XCTAssertEqual(icon.intrinsicContentSize.width, 18)
    }

    func testAccentSwatchesReportOnlyUserChanges() {
        var changes: [AccentColor] = []
        let view = UDAccentSwatchesView(selection: .blue) { changes.append($0) }
        let buttons = view.subviews[0].subviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.count, AccentColor.allCases.count)
        view.selection = .green
        XCTAssertEqual(changes, [])
        XCTAssertEqual(buttons.map { $0.isAccessibilitySelected() }, AccentColor.allCases.map { $0 == .green })
        buttons[AccentColor.allCases.firstIndex(of: .red)!].performClick(nil)
        XCTAssertEqual(changes, [.red])
        XCTAssertEqual(view.selection, .red)
    }

    func testRailButtonKeepsSizeAndReportsSelection() {
        var presses = 0
        let button = UDRailButtonView("历史", symbol: "clock", selectedSymbol: "clock.fill") { presses += 1 }
        XCTAssertEqual(button.intrinsicContentSize, NSSize(width: UD.Layout.railButton, height: UD.Layout.railButton))
        XCTAssertEqual(button.accessibilityLabel(), "历史")
        button.isSelected = true
        XCTAssertTrue(button.isAccessibilitySelected())
        button.performClick(nil)
        button.isEnabled = false
        button.performClick(nil)
        XCTAssertEqual(presses, 1)
    }

    func testSidebarRowFillsWidthAndReportsState() {
        var presses = 0
        let row = UDSidebarRowView("Production", systemImage: "server.rack", count: 12, isSelected: true) { presses += 1 }
        _ = host(UDDialogStack.group([row, UDDialogStack.spacer()]), width: 220)
        XCTAssertEqual(row.frame.size, NSSize(width: 220, height: 28))
        XCTAssertTrue(row.isAccessibilitySelected())
        XCTAssertEqual(row.accessibilityLabel(), "Production")
        row.performClick(nil)
        XCTAssertEqual(presses, 1)
    }
}
#endif
