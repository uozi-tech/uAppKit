#if canImport(AppKit)
import AppKit
import SwiftUI

// 设置页的 AppKit 版，尺寸与文字样式同 `Settings/UDSettings.swift`（`UDSettingsMetrics`、`UDTextStyle`）。
//
//     UDSettingsPageView(title: "通用", subtitle: "启动与更新", sections: [
//         UDSettingsGroupView(title: "启动", rows: [
//             UDSettingsRowView("登录时启动", hint: "…", trailing: toggle),
//         ], footer: "…"),
//     ])
//
// 行和分组可以随时 `isHidden`，不占位；一组里的行全藏起来时卡片也不画。

/// 设置页：内容列最宽 640、靠左，窄了跟着缩，高了自己滚。
public final class UDSettingsPageView: NSView {
    private let scroll = NSScrollView()
    private let background: Color

    /// - Parameter background: 页面底色，分组卡片跟着用同一个底。
    public init(title: String? = nil, subtitle: String? = nil, sections: [NSView], background: Color = UD.bg) {
        self.background = background
        super.init(frame: .zero)
        wantsLayer = true

        var views = sections
        if let title {
            let header = UDDialogStack.group([UDLabel(title, style: .page)] + (subtitle.map { [UDLabel($0, style: .note, color: UDNSColor.text3)] } ?? []),
                                             spacing: 4)
            views.insert(header, at: 0)
        }
        let column = UDDialogStack.group(views, spacing: UDSettingsMetrics.groupSpacing)
        if title != nil { column.setCustomSpacing(UDSettingsMetrics.groupSpacing - 4, after: views[0]) }

        let document = UDFlippedView()
        for view in [scroll, document, column] { view.translatesAutoresizingMaskIntoConstraints = false }
        document.addSubview(column)
        scroll.contentView = UDFlippedClipView()
        scroll.documentView = document
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        addSubview(scroll)

        let fills = column.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -32)
        fills.priority = .init(480)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            column.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 32),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: 24),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -32),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: UDSettingsMetrics.contentMaxWidth),
            column.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -32), fills,
        ])
        for case let group as UDSettingsGroupView in sections { group.surface = background }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        NSColor(background).setFill()
        bounds.fill()
    }
}

/// 分组卡片：标题在上、1pt 描边的圆角卡片、脚注在下。
public final class UDSettingsGroupView: NSView {
    public var title: String? { didSet { set(titleLabel, title) } }
    public var footer: String? { didSet { set(footerLabel, footer) } }
    /// 卡片底色，跟页面同底。
    public var surface: Color {
        get { card.surface }
        set { card.surface = newValue }
    }

    private let titleLabel = UDLabel(style: .emphasis)
    private let footerLabel = UDLabel(style: .note, color: UDNSColor.text3)
    private let card = UDSettingsCard()
    private let rowStack: NSStackView
    private var observers: [NSKeyValueObservation] = []

    public init(title: String? = nil, rows: [NSView], footer: String? = nil) {
        self.title = title
        self.footer = footer
        rowStack = UDDialogStack.group(rows, spacing: 0)
        super.init(frame: .zero)
        rowStack.edgeInsets = NSEdgeInsets(top: UDSettingsMetrics.cardPadding, left: 0, bottom: UDSettingsMetrics.cardPadding, right: 0)
        card.embed(rowStack)
        let stack = UDDialogStack.group([titleLabel, card, footerLabel], spacing: 8)
        embed(stack)
        set(titleLabel, title)
        set(footerLabel, footer)
        rows.forEach(watch)
        syncCard()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    /// 换掉全部行（设备列表这类会增减的内容）。
    public func setRows(_ rows: [NSView]) {
        observers = []
        rowStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for row in rows {
            rowStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowStack.widthAnchor).isActive = true
            watch(row)
        }
        syncCard()
    }

    private func set(_ label: UDLabel, _ text: String?) {
        label.text = text ?? ""
        label.isHidden = text == nil
    }

    private func watch(_ row: NSView) {
        observers.append(row.observe(\.isHidden) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.syncCard() }
        })
    }

    private func syncCard() { card.isHidden = rowStack.arrangedSubviews.allSatisfy(\.isHidden) }
}

private final class UDSettingsCard: NSView {
    var surface: Color = UD.bg { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = UDSettingsMetrics.cardRadius
        UDNativeDrawing.fill(UDNativeDrawing.roundedPath(bounds, radius: radius), NSColor(surface))
        UDNativeDrawing.stroke(UDNativeDrawing.roundedPath(bounds.insetBy(dx: 0.5, dy: 0.5), radius: radius - 0.5),
                               NSColor(UDSettingsLine.card), width: 1)
    }
}

/// 卡片行：左侧标题（可带说明、图标），右侧控件垂直居中。说明太长时折行，控件保持完整。
/// 右侧控件没有自己的读屏名字时借行标题，左侧标题随即不再单独朗读，免得同一个名字读两遍。
public final class UDSettingsRowView: NSView {
    public var label: String { didSet { titleLabel.text = label } }
    public var hint: String? {
        didSet {
            hintLabel.text = hint ?? ""
            hintLabel.isHidden = hint == nil
        }
    }

    private let titleLabel: UDLabel
    private let hintLabel: UDLabel

    public init(_ label: String, hint: String? = nil, icon: String? = nil, hintStyle: UDSettingsHintStyle = .text, isNested: Bool = false,
                trailing: NSView? = nil) {
        self.label = label
        self.hint = hint
        titleLabel = UDLabel(label, yieldsWidth: true)
        hintLabel = UDLabel(hint ?? "", style: hintStyle == .text ? .note : .code, color: UDNSColor.text3, yieldsWidth: true)
        super.init(frame: .zero)
        hintLabel.isHidden = hint == nil
        hintLabel.isSelectable = hintStyle == .monospaced
        let text = UDDialogStack.group([titleLabel, hintLabel], spacing: UDSettingsMetrics.textGap)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        var views: [NSView] = [text]
        if let icon {
            let symbol = UDSymbolView(icon, size: 14, color: UDNSColor.text2)
            let slot = UDDialogStack.centered(symbol, width: 20)
            views.insert(slot, at: 0)
        }
        if let trailing { views.append(trailing) }
        let row = UDDialogStack.row(views, spacing: icon == nil ? 16 : 12)
        row.edgeInsets = NSEdgeInsets(top: UDSettingsMetrics.rowPadding, left: UDSettingsMetrics.rowInset,
                                      bottom: UDSettingsMetrics.rowPadding, right: UDSettingsMetrics.rowInset)
        if isNested {
            row.edgeInsets.left += UDSettingsMetrics.nestedIndent
            addNestedMark()
        }
        embed(row)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        if let trailing, trailing is NSControl || trailing.isAccessibilityElement(),
           ["", label].contains(trailing.accessibilityLabel() ?? "") {
            trailing.setAccessibilityLabel(label)
            titleLabel.setAccessibilityElement(false)
            titleLabel.cell?.setAccessibilityElement(false)
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }
}

extension UDSettingsRowView {
    /// 子项缩进处的「↳」。
    private func addNestedMark() {
        let mark = UDSymbolView("arrow.turn.down.right", size: 10, weight: .medium, color: UDNSColor.text4)
        mark.translatesAutoresizingMaskIntoConstraints = false
        addSubview(mark)
        NSLayoutConstraint.activate([
            mark.centerXAnchor.constraint(equalTo: leadingAnchor, constant: UDSettingsMetrics.rowInset + UDSettingsMetrics.nestedIndent / 2),
            mark.centerYAnchor.constraint(equalTo: topAnchor, constant: 20),
        ])
    }
}

/// 卡片里自由排版的一块（输入框加按钮之类）：只给统一的行内边距。
public final class UDSettingsBlockView: NSView {
    public init(_ content: NSView) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        let (inset, padding) = (UDSettingsMetrics.rowInset, UDSettingsMetrics.rowPadding)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            content.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: padding),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }
}

/// 列表行：圆角方块图标、主副文案、右侧状态与动作。用于「一项一个对象」的列表。
public final class UDSettingsListRowView: NSView {
    public enum Icon {
        case symbol(String)
        case monogram(String)
    }

    /// - Parameter subtitleStyle: `.monospaced` 时单行、从中间截断、可选中（路径、地址）。
    public init(icon: Icon, tint: NSColor, title: String, subtitle: String? = nil, subtitleStyle: UDSettingsHintStyle = .text,
                trailing: [NSView] = []) {
        super.init(frame: .zero)
        var lines = [UDLabel(title, lines: 1, yieldsWidth: true)]
        if let subtitle {
            let label = subtitleStyle == .text
                ? UDLabel(subtitle, style: .note, color: UDNSColor.text3, lines: 2, yieldsWidth: true)
                : UDLabel(subtitle, style: .code, color: UDNSColor.text3, lines: 1, truncation: .byTruncatingMiddle, yieldsWidth: true)
            label.isSelectable = subtitleStyle == .monospaced
            lines.append(label)
        }
        let text = UDDialogStack.group(lines, spacing: UDSettingsMetrics.textGap)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = UDDialogStack.row([UDSettingsIconTile(icon: icon, tint: tint), text] + trailing, spacing: 12)
        row.edgeInsets = NSEdgeInsets(top: UDSettingsMetrics.rowPadding, left: UDSettingsMetrics.rowInset,
                                      bottom: UDSettingsMetrics.rowPadding, right: UDSettingsMetrics.rowInset)
        embed(row)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }
}

private final class UDSettingsIconTile: NSView {
    private let icon: UDSettingsListRowView.Icon
    private let tint: NSColor

    init(icon: UDSettingsListRowView.Icon, tint: NSColor) {
        self.icon = icon
        self.tint = tint
        super.init(frame: .zero)
        wantsLayer = true
        let side = UDSettingsMetrics.listIcon
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: side), heightAnchor.constraint(equalToConstant: side)])
        UDAccentRefresh.shared.add(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        UDNativeDrawing.withOpacity(0.14) { UDNativeDrawing.fill(UDNativeDrawing.roundedPath(bounds, radius: 7), tint) }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        switch icon {
        case .symbol(let name):
            UDNativeDrawing.symbol(name, size: 13, weight: .medium, color: tint, center: center)
        case .monogram(let text):
            let base = NSFont.systemFont(ofSize: 12, weight: .semibold)
            let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 12) } ?? base
            UDPanelNativeStyle.drawSingleLine(text, font: font, color: tint, x: 0, width: bounds.width, centerY: center.y, alignment: .center)
        }
    }
}

/// 卡片内的空态：居中符号 + 一句话。
public final class UDSettingsEmptyRowView: NSView {
    public init(symbol: String, text: String) {
        super.init(frame: .zero)
        let label = UDLabel(text, style: .note, color: UDNSColor.text3)
        label.alignment = .center
        let stack = NSStackView(views: [UDSymbolView(symbol, size: 20, weight: .light, color: UDNSColor.text4), label])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: UDSettingsMetrics.rowInset, bottom: 14, right: UDSettingsMetrics.rowInset)
        embed(stack)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }
}

/// 状态：符号（或圆点）+ 一行文字，放在行尾。
public final class UDSettingsStatusView: NSView {
    public init(symbol: String?, color: NSColor, text: String) {
        super.init(frame: .zero)
        let mark: NSView = symbol.map { UDSymbolView($0, size: 12, color: color) } ?? UDStatusDotView(color: color, diameter: 7)
        embed(UDDialogStack.row([mark, UDLabel(text, style: .note, color: UDNSColor.text2, lines: 1)], spacing: 6))
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }

    public convenience init(symbol: String?, tone: UDSettingsTone, text: String) {
        self.init(symbol: symbol, color: NSColor(tone.color), text: text)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }
}

/// 卡片里的一行提示（错误、待批准……）：带色调的符号 + 可选中的文字。
public final class UDSettingsNoteView: NSView {
    public init(tone: UDSettingsTone, text: String) {
        super.init(frame: .zero)
        let quiet = tone == .muted || tone == .neutral
        let label = UDLabel(text, style: .note, color: quiet ? UDNSColor.text3 : NSColor(tone.color), yieldsWidth: true)
        label.isSelectable = true
        let row = UDDialogStack.row([UDSymbolView(Self.symbol(tone), size: 12, weight: .medium, color: NSColor(tone.color)), label], spacing: 8)
        row.alignment = .top
        row.edgeInsets = NSEdgeInsets(top: 10, left: UDSettingsMetrics.rowInset, bottom: 10, right: UDSettingsMetrics.rowInset)
        embed(row)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private static func symbol(_ tone: UDSettingsTone) -> String {
        switch tone {
        case .danger: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .success: "checkmark.circle.fill"
        case .active, .neutral, .muted: "info.circle"
        }
    }
}

/// 行尾的「⋯」菜单：把次要 / 危险动作收进去。`help` 是悬停提示和读屏名字。
public final class UDMoreButtonView: UDNativeButton {
    private let dropdown: UDDropdownMenu

    public init(help: String, menuWidth: CGFloat = 200, items: @escaping () -> [UDMenuItem]) {
        dropdown = UDDropdownMenu(width: menuWidth, alignment: .trailing, items: items)
        super.init()
        toolTip = help
        setAccessibilityLabel(help)
        dropdown.onOpenChange = { [weak self] _ in self?.refresh() }
        onPress = { [weak self] in
            guard let self else { return }
            dropdown.toggle(from: self)
        }
    }

    override var contentSize: CGSize { CGSize(width: 28, height: 28) }
    override var contentOpacity: CGFloat { isEnabled ? 1 : UDPlainButtonStyle.disabledOpacity }
    override var shapePath: CGPath {
        UDNativeDrawing.roundedPath(CGRect(x: bounds.midX - 14, y: bounds.midY - 14, width: 28, height: 28), radius: 7)
    }

    override func drawContent() {
        let active = dropdown.isOpen || showsHover
        UDNativeDrawing.fill(shapePath, NSColor(active ? UD.button2Hover : UD.button2))
        UDNativeDrawing.symbol("ellipsis", size: 13, weight: .medium, color: NSColor(active ? UD.text : UD.text2),
                               center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

// MARK: - 内部小工具

final class UDFlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class UDFlippedClipView: NSClipView {
    override var isFlipped: Bool { true }
}

extension NSView {
    /// 把 `child` 四边贴满自己。
    func embed(_ child: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: leadingAnchor), child.trailingAnchor.constraint(equalTo: trailingAnchor),
            child.topAnchor.constraint(equalTo: topAnchor), child.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

extension UDDialogStack {
    /// 固定宽的槽里居中放一个小图形，一列图标因此对得齐。
    static func centered(_ view: NSView, width: CGFloat) -> NSView {
        let slot = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        slot.addSubview(view)
        NSLayoutConstraint.activate([
            slot.widthAnchor.constraint(equalToConstant: width),
            view.centerXAnchor.constraint(equalTo: slot.centerXAnchor), view.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
            slot.heightAnchor.constraint(greaterThanOrEqualTo: view.heightAnchor),
        ])
        return slot
    }
}
#endif
