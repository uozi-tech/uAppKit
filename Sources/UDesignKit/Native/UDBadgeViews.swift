#if canImport(AppKit)
import AppKit
import SwiftUI

/// 小标签：分组芯片、计数徽标、键帽共用一个视图，区别只在字体、底色和尺寸。
///
/// ```swift
/// UDBadgeView(chip: "生产环境", tint: UDNSColor.warning)
/// UDBadgeView(count: 12, accent: true)
/// UDBadgeView(key: "⌘K")
/// ```
public final class UDBadgeView: NSView, UDSelfSizing {
    private enum Style {
        case chip(NSColor?)
        case count(accent: Bool)
        case key
    }

    public var text: String {
        didSet {
            guard text != oldValue else { return }
            invalidateIntrinsicContentSize()
            notifyManualParent()
            needsDisplay = true
        }
    }
    private let style: Style

    /// 分组芯片；`tint` 为 nil 时是中性灰。
    public convenience init(chip text: String, tint: NSColor? = nil) { self.init(text, style: .chip(tint)) }
    /// 计数徽标；`accent` 为高亮态。
    public convenience init(count: Int, accent: Bool = false) { self.init(String(count), style: .count(accent: accent)) }
    /// 键帽，按 `UFormat.shortcut` 排键位顺序。
    public convenience init(key: String) { self.init(UFormat.shortcut(key), style: .key) }

    private init(_ text: String, style: Style) {
        self.text = text
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        // 芯片是用户起的名字，可能很长，窄了就截断；计数和键帽截了就没法读。
        if case .chip = style { setContentCompressionResistancePriority(UDNativeLayout.textCompression, for: .horizontal) }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        UDAccentRefresh.shared.add(self)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override func accessibilityValue() -> Any? { text }

    private var font: NSFont {
        if case .chip = style { return UDNSFont.caption }
        return UDNSFont.mono(10.5)
    }

    private var padding: CGFloat {
        if case .chip = style { return 8 }
        return 5
    }

    public override var isFlipped: Bool { true }

    public override var intrinsicContentSize: NSSize {
        let width = UDPanelNativeStyle.textWidth(text, font: font) + padding * 2
        switch style {
        case .chip: return NSSize(width: width, height: UDPanelNativeStyle.singleLineHeight(font) + 4)
        case .count: return NSSize(width: max(width, 18), height: 18)
        case .key: return NSSize(width: max(width, 18), height: 20)
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        var radius = UD.Radius.xs
        var ink = NSColor(UD.text2)
        var fill = NSColor(UD.uw03)
        var opacity: CGFloat = 1
        switch style {
        case .chip(let tint):
            ink = tint ?? NSColor(UD.text3)
            if let tint {
                fill = tint
                opacity = 0.14
            }
        case .count(let accent):
            radius = 9
            if accent {
                ink = NSColor(UD.accentInk)
                fill = NSColor(UD.accentTint)
            }
        case .key:
            break
        }
        UDNativeDrawing.withOpacity(opacity) { UDNativeDrawing.fill(UDNativeDrawing.roundedPath(bounds, radius: radius), fill) }
        UDPanelNativeStyle.drawSingleLine(text, font: font, color: ink, x: padding, width: max(bounds.width - padding * 2, 0),
                                          centerY: bounds.midY, alignment: .center)
    }
}

/// 状态点；`pulses` 时外面有一圈呼吸光晕（「减弱动态效果」打开时不动）。
public final class UDStatusDotView: NSView, UDSelfSizing {
    public var color: NSColor { didSet { refresh() } }
    public var pulses: Bool { didSet { if pulses != oldValue { refresh() } } }

    private let diameter: CGFloat
    private let halo = UDMotionView(frame: .zero)

    public init(color: NSColor, diameter: CGFloat = 8, pulses: Bool = false) {
        self.color = color
        self.diameter = diameter
        self.pulses = pulses
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(halo)
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            setContentHuggingPriority(.required, for: axis)
            setContentCompressionResistancePriority(.required, for: axis)
        }
        refresh()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override var intrinsicContentSize: NSSize { NSSize(width: diameter, height: diameter) }

    private var dot: CGRect { CGRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2, width: diameter, height: diameter) }

    private func refresh() {
        needsDisplay = true
        halo.isHidden = !pulses || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !halo.isHidden else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // 参数同 `UDHostDot` 的 `UDPulseHalo`。
            halo.configure(content: .fill(cornerRadius: nil, size: nil),
                           motion: UDMotion(opacity: .init(from: 0.18 * 0.18, to: 0), scale: .init(from: 0.9, to: 1.1), duration: 2.4,
                                            autoreverses: true, timing: .easeInEaseOut),
                           color: color.cgColor)
        }
    }

    public override func layout() {
        super.layout()
        halo.frame = dot.insetBy(dx: -2, dy: -2)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    public override func draw(_ dirtyRect: NSRect) {
        UDNativeDrawing.fill(CGPath(ellipseIn: dot, transform: nil), color)
    }
}

/// `UDSidebarRow` 的 AppKit 版。`iconColor` 是语义色（分组色），选中时不改它；nil 时跟着选中态变。
public final class UDSidebarRowView: UDNativeButton {
    public var systemImage: String { didSet { if systemImage != oldValue { refresh() } } }
    public var iconColor: NSColor? { didSet { refresh() } }
    /// 行尾计数；nil 不显示。
    public var count: Int? { didSet { if count != oldValue { refresh() } } }
    /// 悬停时在行尾显示的快捷键，优先于计数。
    public var shortcutHint: String? { didSet { refresh() } }
    public var isSelected: Bool {
        didSet {
            guard isSelected != oldValue else { return }
            setAccessibilitySelected(isSelected)
            refresh()
        }
    }

    private static let font = UDNSFont.font(13)
    private static let countFont = UDNSFont.mono(11)
    private static let hintFont = UDNSFont.mono(10.5)

    public init(_ title: String, systemImage: String = "circle", iconColor: NSColor? = nil, count: Int? = nil, shortcutHint: String? = nil,
                isSelected: Bool = false, onPress: (() -> Void)? = nil) {
        self.systemImage = systemImage
        self.iconColor = iconColor
        self.count = count
        self.shortcutHint = shortcutHint
        self.isSelected = isSelected
        super.init()
        self.title = title
        self.onPress = onPress
        setAccessibilitySelected(isSelected)
        setContentHuggingPriority(.init(1), for: .horizontal)
        allowTextCompression()
    }

    public override var title: String { didSet { if title != oldValue { contentChanged() } } }

    public override func accessibilityValue() -> Any? { count.map(String.init) }

    override var contentSize: CGSize {
        CGSize(width: UDPanelNativeStyle.textWidth(title, font: Self.font) + 38, height: 28)
    }

    override var contentOpacity: CGFloat { isEnabled ? 1 : UDPlainButtonStyle.disabledOpacity }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: UD.Radius.sm) }

    override func drawContent() {
        if isSelected || showsHover { UDNativeDrawing.fill(shapePath, NSColor(isSelected ? UD.rowSelected : UD.rowHover)) }
        let midY = bounds.midY
        UDNativeDrawing.symbol(systemImage, size: 12.5, weight: .regular, color: iconColor ?? NSColor(isSelected ? UD.accentInk : UD.text3),
                               center: CGPoint(x: leadingX(8, width: 14) + 7, y: midY))
        var trailing: CGFloat = 8
        if showsHover, let shortcutHint {
            let text = UFormat.shortcut(shortcutHint)
            let width = max(UDPanelNativeStyle.textWidth(text, font: Self.hintFont) + 10, 18)
            let cap = CGRect(x: leadingX(bounds.width - trailing - width, width: width), y: midY - 10, width: width, height: 20)
            UDNativeDrawing.fill(UDNativeDrawing.roundedPath(cap, radius: UD.Radius.xs), NSColor(UD.uw03))
            UDPanelNativeStyle.drawSingleLine(text, font: Self.hintFont, color: NSColor(UD.text2), x: cap.minX, width: width, centerY: midY, alignment: .center)
            trailing += width + 8
        } else if let count {
            let text = String(count), width = UDPanelNativeStyle.textWidth(text, font: Self.countFont)
            UDPanelNativeStyle.drawSingleLine(text, font: Self.countFont, color: NSColor(UD.text3),
                                              x: leadingX(bounds.width - trailing - width, width: width), width: width, centerY: midY)
            trailing += width + 8
        }
        let width = max(bounds.width - 30 - trailing, 0)
        UDPanelNativeStyle.drawSingleLine(title, font: Self.font, color: NSColor(isSelected ? UD.accentInk : UD.text2),
                                          x: leadingX(30, width: width), width: width, centerY: midY, alignment: isRTL ? .right : .left)
    }
}
#endif
