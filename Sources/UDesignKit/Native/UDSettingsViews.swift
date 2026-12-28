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
public final class UDSettingsPageView: NSView, UDManualSizing {
    private let scroll = NSScrollView()
    private let document = UDFlippedView()
    private let column: UDStackColumn
    private let background: Color

    /// - Parameter background: 页面底色，分组卡片跟着用同一个底。
    public init(title: String? = nil, subtitle: String? = nil, sections: [NSView], background: Color = UD.bg) {
        self.background = background
        var views = sections
        if let title {
            views.insert(UDStackColumn([UDLabel(title, style: .page)] + (subtitle.map { [UDLabel($0, style: .note, color: UDNSColor.text3)] } ?? []), spacing: 4), at: 0)
        }
        column = UDStackColumn(views, spacing: UDSettingsMetrics.groupSpacing)
        if title != nil { column.setSpacing(UDSettingsMetrics.groupSpacing - 4, after: views[0]) }
        super.init(frame: .zero)
        wantsLayer = true
        scroll.contentView = UDFlippedClipView()
        scroll.documentView = document
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        document.owner = self
        document.addSubview(column)
        addSubview(scroll)
        for case let group as UDSettingsGroupView in sections { group.surface = background }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    func height(for width: CGFloat) -> CGFloat { column.height(for: columnWidth(width)) + Self.top + Self.bottom }
    func contentSizeChanged() { needsLayout = true }

    private static let side: CGFloat = 32, top: CGFloat = 24, bottom: CGFloat = 32
    private func columnWidth(_ width: CGFloat) -> CGFloat { max(0, min(UDSettingsMetrics.contentMaxWidth, width - Self.side * 2)) }

    public override func layout() {
        super.layout()
        guard !bounds.isEmpty else { return }
        scroll.place(bounds)
        let width = scroll.contentView.bounds.width, columnWidth = columnWidth(width), height = height(for: width)
        document.place(NSRect(x: 0, y: 0, width: width, height: height))
        column.place(NSRect(x: isRightToLeft ? width - Self.side - columnWidth : Self.side, y: Self.top,
                            width: columnWidth, height: height - Self.top - Self.bottom))
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // 只设图层底色：整页大小的位图，拉伸窗口时每一帧都要重画、重传一遍。
    public override var wantsUpdateLayer: Bool { true }

    public override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = NSColor(background).cgColor }
    }
}

/// 分组卡片：标题在上、1pt 描边的圆角卡片、脚注在下。
public final class UDSettingsGroupView: UDStackColumn {
    public var title: String? { didSet { set(titleLabel, title) } }
    public var footer: String? { didSet { set(footerLabel, footer) } }
    /// 卡片底色，跟页面同底。
    public var surface: Color {
        get { card.surface }
        set { card.surface = newValue }
    }

    private let titleLabel = UDLabel(style: .emphasis)
    private let footerLabel = UDLabel(style: .note, color: UDNSColor.text3)
    private let card: UDSettingsCard

    public init(title: String? = nil, rows: [NSView], footer: String? = nil) {
        self.title = title
        self.footer = footer
        card = UDSettingsCard(rows, padding: UDSettingsMetrics.cardPadding)
        super.init([titleLabel, card, footerLabel], spacing: 8)
        set(titleLabel, title)
        set(footerLabel, footer)
        syncCard()
        card.onVisibilityChange = { [weak self] in self?.syncCard() }
    }

    /// 换掉全部行（设备列表这类会增减的内容）。
    public func setRows(_ rows: [NSView]) {
        card.setViews(rows)
        syncCard()
    }

    private func set(_ label: UDLabel, _ text: String?) {
        label.text = text ?? ""
        label.isHidden = text == nil
    }

    private func syncCard() { card.isHidden = card.views.allSatisfy(\.isHidden) }
}

private final class UDSettingsCard: UDStackColumn {
    var surface: Color = UD.bg { didSet { needsDisplay = true } }

    override init(_ views: [NSView] = [], spacing: CGFloat = 0, padding: CGFloat = 0) {
        super.init(views, spacing: spacing, padding: padding)
        wantsLayer = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // 边框和底色都交给图层，不留整张卡片的位图（拉伸时同样每帧重画）。
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor(surface).cgColor
            layer?.borderColor = NSColor(UDSettingsLine.card).cgColor
        }
        layer?.borderWidth = 1
        layer?.cornerRadius = UDSettingsMetrics.cardRadius
        layer?.cornerCurve = .continuous
    }
}

/// 设置行的底子：左边图形、中间一到两段文字、右侧控件垂直居中。文字先让出宽度，放不下就折行；控件保持完整。
public class UDSettingsTextRowView: UDManualView {
    struct Mark {
        let view: NSView
        /// 占的宽，图形在里面居中。
        let width: CGFloat
        /// 贴着第一行文字的上沿，而不是整行居中。
        var isTopAligned = false
    }

    private let mark: Mark?
    private let lines: [UDLabel]
    private var trailing: [NSView] = []
    /// 控件自己（`trailing` 里装的可能是隔着的那一层）。
    private let controls: [NSView]
    private let spacing: CGFloat
    private let indent: CGFloat
    private let minHeight: CGFloat
    private var observers: [NSKeyValueObservation] = []

    init(mark: Mark?, lines: [UDLabel], trailing controls: [NSView], spacing: CGFloat, indent: CGFloat = 0, minHeight: CGFloat = 44) {
        self.mark = mark
        self.lines = lines
        self.controls = controls
        self.spacing = spacing
        self.indent = indent
        self.minHeight = minHeight
        super.init()
        if let mark { addSubview(mark.view) }
        lines.filter { !$0.isHidden }.forEach(addSubview)
        for control in controls {
            // 外面给它定过尺寸的、自己用约束排的，隔一层放。
            let item = control is UDSelfSizing && control.constraints.isEmpty ? control : UDFittingSlot(control, width: Self.isFlexible(control) ? .stretches : .natural)
            item.translatesAutoresizingMaskIntoConstraints = true
            trailing.append(item)
            addSubview(item)
            observers.append(control.observe(\.isHidden, options: [.old, .new]) { [weak self] _, change in
                guard change.oldValue != change.newValue else { return }
                MainActor.assumeIsolated { self?.contentSizeChanged() }
            })
        }
    }

    /// 右侧能伸缩的（输入框）占满文字剩下的宽。
    private static func isFlexible(_ view: NSView) -> Bool {
        view.contentHuggingPriority(for: .horizontal).rawValue < NSLayoutConstraint.Priority.defaultLow.rawValue
    }

    private var textInset: CGFloat { UDSettingsMetrics.rowInset + indent + (mark.map { $0.width + spacing } ?? 0) }
    private var textWidth: CGFloat { lines.filter { !$0.isHidden }.map(\.naturalSize.width).max() ?? 0 }

    override func contentSizeChanged() {
        for line in lines where !line.isHidden && line.superview !== self { addSubview(line) }
        super.contentSizeChanged()
    }

    private struct Plan {
        var textWidth: CGFloat = 0
        var textHeights: [CGFloat] = []
        var controls: [(view: NSView, size: NSSize)] = []
        var height: CGFloat = 0

        var textHeight: CGFloat {
            let shown = textHeights.filter { $0 > 0 }
            return shown.reduce(0, +) + UDSettingsMetrics.textGap * CGFloat(max(0, shown.count - 1))
        }
    }

    private func plan(_ width: CGFloat) -> Plan {
        var plan = Plan()
        let room = max(0, width - textInset - UDSettingsMetrics.rowInset)
        let shown = zip(controls, trailing).filter { !$0.0.isHidden }
        let gaps = spacing * CGFloat(shown.count)
        plan.controls = shown.map { control, item in
            let size = (item as? UDFittingSlot)?.fittingContentSize ?? item.intrinsicContentSize
            return (item, size)
        }
        var used = plan.controls.map(\.size.width).reduce(0, +)
        let isFinite = width < .greatestFiniteMagnitude
        if isFinite, let index = shown.firstIndex(where: { Self.isFlexible($0.0) }) {
            let rest = room - gaps - (used - plan.controls[index].size.width) - textWidth
            let wide = max(plan.controls[index].size.width, min(rest, (plan.controls[index].view as? UDFittingSlot)?.maximumContentWidth ?? rest))
            used += wide - plan.controls[index].size.width
            plan.controls[index].size.width = wide
        }
        // 标题要折行了，先看控件肯不肯变窄。
        if isFinite, textWidth > room - gaps - used {
            for index in plan.controls.indices {
                guard let slot = plan.controls[index].view as? UDFittingSlot else { continue }
                let width = plan.controls[index].size.width, narrow = max(min(slot.minimumContentWidth, width), width - (textWidth - (room - gaps - used)))
                guard narrow < width else { continue }
                used -= width - narrow
                plan.controls[index].size.width = narrow
            }
        }
        // 控件自己都放不下时，从最宽的压起，它自己截断文字。
        let limit = max(0, room - spacing * CGFloat(max(0, shown.count - 1)))
        if isFinite, used > limit, let index = plan.controls.indices.max(by: { plan.controls[$0].size.width < plan.controls[$1].size.width }) {
            let narrow = max(0, plan.controls[index].size.width - (used - limit))
            used += narrow - plan.controls[index].size.width
            plan.controls[index].size.width = narrow
        }
        plan.textWidth = max(0, room - gaps - used)
        plan.textHeights = lines.map { $0.isHidden ? 0 : $0.height(for: plan.textWidth) }
        plan.height = ceil(max(minHeight, max(plan.textHeight, plan.controls.map(\.size.height).max() ?? 0) + UDSettingsMetrics.rowPadding * 2))
        return plan
    }

    override func height(for width: CGFloat) -> CGFloat { plan(width).height }

    public override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let plan = plan(bounds.width), scale = window?.backingScaleFactor ?? 2
        func put(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ size: NSSize) {
            view.place(NSRect(x: ((isRightToLeft ? bounds.width - x - size.width : x) * scale).rounded() / scale, y: (y * scale).rounded() / scale,
                              width: size.width, height: size.height))
        }
        let top = (bounds.height - plan.textHeight) / 2
        var y = top
        for (label, height) in zip(lines, plan.textHeights) where height > 0 {
            put(label, textInset, y, NSSize(width: plan.textWidth, height: height))
            y += height + UDSettingsMetrics.textGap
        }
        var end = bounds.width - UDSettingsMetrics.rowInset
        for (view, size) in plan.controls.reversed() {
            // 高度差是奇数时往上取，和用约束排时一致。
            put(view, end - size.width, (bounds.height - size.height) / 2 - 0.01, size)
            end -= size.width + spacing
        }
        if let mark {
            let size = mark.view.intrinsicContentSize
            put(mark.view, textInset - spacing - mark.width + (mark.width - size.width) / 2,
                mark.isTopAligned ? top : (bounds.height - size.height) / 2 - 0.01, size)
        }
    }
}

/// 卡片行：左侧标题（可带说明、图标），右侧控件垂直居中。说明太长时折行，控件保持完整。
/// 右侧控件没有自己的读屏名字时借行标题，左侧标题随即不再单独朗读，免得同一个名字读两遍。
public final class UDSettingsRowView: UDSettingsTextRowView {
    public var label: String {
        didSet {
            titleLabel.text = label
        }
    }
    public var hint: String? {
        didSet {
            hintLabel.text = hint ?? ""
            hintLabel.isHidden = hint == nil
            contentSizeChanged()
        }
    }

    private let titleLabel: UDLabel
    private let hintLabel: UDLabel
    /// 子项缩进处的「↳」。
    private let nestedMark: UDSymbolView?

    public init(_ label: String, hint: String? = nil, icon: String? = nil, hintStyle: UDSettingsHintStyle = .text, isNested: Bool = false,
                trailing: NSView? = nil) {
        self.label = label
        self.hint = hint
        titleLabel = UDLabel(label, yieldsWidth: true)
        hintLabel = UDLabel(hint ?? "", style: hintStyle == .text ? .note : .code, color: UDNSColor.text3, yieldsWidth: true)
        hintLabel.isHidden = hint == nil
        hintLabel.isSelectable = hintStyle == .monospaced
        nestedMark = isNested ? UDSymbolView("arrow.turn.down.right", size: 10, weight: .medium, color: UDNSColor.text4) : nil
        super.init(mark: icon.map { Mark(view: UDSymbolView($0, size: 14, color: UDNSColor.text2), width: 20) }, lines: [titleLabel, hintLabel],
                   trailing: trailing.map { [$0] } ?? [], spacing: icon == nil ? 16 : 12, indent: isNested ? UDSettingsMetrics.nestedIndent : 0)
        if let nestedMark { addSubview(nestedMark) }
        if let trailing, trailing is NSControl || trailing.isAccessibilityElement(),
           ["", label].contains(trailing.accessibilityLabel() ?? "") {
            trailing.setAccessibilityLabel(label)
            titleLabel.setAccessibilityElement(false)
            titleLabel.cell?.setAccessibilityElement(false)
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override func layout() {
        super.layout()
        guard let nestedMark else { return }
        let size = nestedMark.intrinsicContentSize, scale = window?.backingScaleFactor ?? 2, x = UDSettingsMetrics.rowInset + UDSettingsMetrics.nestedIndent / 2
        let center = isRightToLeft ? bounds.width - x : x
        nestedMark.place(NSRect(x: ((center - size.width / 2) * scale).rounded() / scale, y: ((20 - size.height / 2) * scale).rounded() / scale,
                                width: size.width, height: size.height))
    }
}

/// 卡片里自由排版的一块（输入框加按钮之类）：只给统一的行内边距。
public final class UDSettingsBlockView: NSView {
    public init(_ content: NSView) {
        super.init(frame: .zero)
        embedRow(content)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }
}

/// 列表行：圆角方块图标、主副文案、右侧状态与动作。用于「一项一个对象」的列表。
public final class UDSettingsListRowView: UDSettingsTextRowView {
    public enum Icon {
        case symbol(String)
        case monogram(String)
    }

    /// - Parameter subtitleStyle: `.monospaced` 时单行、从中间截断、可选中（路径、地址）。
    public init(icon: Icon, tint: NSColor, title: String, subtitle: String? = nil, subtitleStyle: UDSettingsHintStyle = .text,
                trailing: [NSView] = []) {
        var lines = [UDLabel(title, lines: 1, yieldsWidth: true)]
        if let subtitle {
            let label = subtitleStyle == .text
                ? UDLabel(subtitle, style: .note, color: UDNSColor.text3, lines: 2, yieldsWidth: true)
                : UDLabel(subtitle, style: .code, color: UDNSColor.text3, lines: 1, truncation: .byTruncatingMiddle, yieldsWidth: true)
            label.isSelectable = subtitleStyle == .monospaced
            lines.append(label)
        }
        super.init(mark: Mark(view: UDSettingsIconTile(icon: icon, tint: tint), width: UDSettingsMetrics.listIcon), lines: lines,
                   trailing: trailing, spacing: 12, minHeight: 50)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }
}

private final class UDSettingsIconTile: NSView {
    private static let monogramFont: NSFont = {
        let base = NSFont.systemFont(ofSize: 12, weight: .semibold)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 12) } ?? base
    }()

    private let icon: UDSettingsListRowView.Icon
    private let tint: NSColor

    init(icon: UDSettingsListRowView.Icon, tint: NSColor) {
        self.icon = icon
        self.tint = tint
        super.init(frame: .zero)
        wantsLayer = true
        UDAccentRefresh.shared.add(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: UDSettingsMetrics.listIcon, height: UDSettingsMetrics.listIcon) }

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
            UDPanelNativeStyle.drawSingleLine(text, font: Self.monogramFont, color: tint, x: 0, width: bounds.width, centerY: center.y, alignment: .center)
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
        embedRow(stack, padding: 14, minHeight: 72)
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
public final class UDSettingsNoteView: UDSettingsTextRowView {
    public init(tone: UDSettingsTone, text: String) {
        let quiet = tone == .muted || tone == .neutral
        let label = UDLabel(text, style: .note, color: quiet ? UDNSColor.text3 : NSColor(tone.color), yieldsWidth: true)
        label.isSelectable = true
        let symbol = UDSymbolView(Self.symbol(tone), size: 12, weight: .medium, color: NSColor(tone.color))
        super.init(mark: Mark(view: symbol, width: symbol.intrinsicContentSize.width, isTopAligned: true), lines: [label], trailing: [], spacing: 8, minHeight: 0)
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

/// 滚动区里的文档视图。
final class UDFlippedView: NSView, UDManualSizing {
    weak var owner: UDManualSizing?
    override var isFlipped: Bool { true }
    func height(for width: CGFloat) -> CGFloat { frame.height }
    func contentSizeChanged() { owner?.contentSizeChanged() }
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

private extension NSView {
    /// 设置行的内边距：上下至少留 `padding`，内容矮时行高取 `minHeight`、内容居中。
    /// 不用 `NSStackView.edgeInsets`：横排居中对齐时它不保证上下的留白，两行说明会顶到边。
    func embedRow(_ content: NSView, padding: CGFloat = UDSettingsMetrics.rowPadding, leading: CGFloat = 0, minHeight: CGFloat = 44) {
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        let hugs = heightAnchor.constraint(equalTo: content.heightAnchor, constant: padding * 2)
        hugs.priority = .init(200)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: UDSettingsMetrics.rowInset + leading),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -UDSettingsMetrics.rowInset),
            content.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: padding),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight), hugs,
        ])
    }
}
#endif
