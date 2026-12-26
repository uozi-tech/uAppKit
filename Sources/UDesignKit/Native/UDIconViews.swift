#if canImport(AppKit)
import AppKit
import SwiftUI

/// `UIconRefView` / `UIcon` 的 AppKit 版：SF 符号或自绘图标，固定 `size × size`，按墨迹居中。只是装饰，读屏不念。
public final class UDIconRefImageView: NSView {
    public var icon: UIconRef { didSet { if icon != oldValue { needsDisplay = true } } }
    public var color: NSColor { didSet { needsDisplay = true } }
    public var size: CGFloat { didSet { if size != oldValue { sizeChanged() } } }

    public init(_ icon: UIconRef, size: CGFloat = 15, color: NSColor = UDNSColor.text2) {
        self.icon = icon
        self.size = size
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            setContentHuggingPriority(.required, for: axis)
            setContentCompressionResistancePriority(.required, for: axis)
        }
        UDAccentRefresh.shared.add(self)
    }

    public convenience init(_ glyph: UIconGlyph, size: CGFloat = 15, color: NSColor = UDNSColor.text2) {
        self.init(.glyph(glyph), size: size, color: color)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private func sizeChanged() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    public override var isFlipped: Bool { true }
    public override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        UDNativeDrawing.icon(icon, size: size, color: color, center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

/// `UDAccentSwatches` 的 AppKit 版：一排强调色色块，选中的那块中央有白色对勾。
///
/// 代码里给 `selection` 赋值不触发 `onChange`。直接管全局强调色用 `.shared()`。
public final class UDAccentSwatchesView: NSView {
    public var selection: AccentColor { didSet { if selection != oldValue { syncSelection() } } }
    public var onChange: ((AccentColor) -> Void)?

    private var swatches: [UDAccentSwatchView] = []
    private var observation: UDObservation?

    public init(selection: AccentColor, size: CGFloat = 26, spacing: CGFloat = 9, onChange: ((AccentColor) -> Void)? = nil) {
        self.selection = selection
        self.onChange = onChange
        super.init(frame: .zero)
        swatches = AccentColor.allCases.map { color in
            UDAccentSwatchView(color, size: size) { [weak self] in
                guard let self, color != self.selection else { return }
                self.selection = color
                self.onChange?(color)
            }
        }
        embed(UDDialogStack.row(swatches, spacing: spacing))
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        syncSelection()
    }

    /// 绑全局 `AccentState.shared`，别处改了强调色也跟着变。
    public static func shared(size: CGFloat = 26, spacing: CGFloat = 9) -> UDAccentSwatchesView {
        let view = UDAccentSwatchesView(selection: AccentState.shared.selected, size: size, spacing: spacing) { AccentState.shared.selected = $0 }
        view.observation = UDObservation { [weak view] in view?.selection = AccentState.shared.selected }
        return view
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private func syncSelection() { for swatch in swatches { swatch.isSelected = swatch.color == selection } }
}

private final class UDAccentSwatchView: UDNativeButton {
    let color: AccentColor
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            setAccessibilitySelected(isSelected)
            refresh()
        }
    }

    private let size: CGFloat
    private let fill: NSColor

    init(_ color: AccentColor, size: CGFloat, onPress: @escaping () -> Void) {
        self.color = color
        self.size = size
        fill = UD.dynNS(color.base(dark: true), color.base(dark: false))
        super.init()
        self.onPress = onPress
        toolTip = color.label
        setAccessibilityLabel(String(localized: "强调色 \(color.label)", bundle: ModuleBundle.bundle))
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    override var contentSize: CGSize { CGSize(width: size, height: size) }
    override var shapePath: CGPath {
        UDNativeDrawing.roundedPath(CGRect(x: bounds.midX - size / 2, y: bounds.midY - size / 2, width: size, height: size), radius: size * 0.27)
    }

    override func drawContent() {
        UDNativeDrawing.fill(shapePath, fill)
        if showsHover, !isSelected { UDNativeDrawing.fill(shapePath, NSColor.white.withAlphaComponent(0.1)) }
        guard isSelected else { return }
        UDNativeDrawing.symbol("checkmark", size: size * 0.46, weight: .bold, color: .white, center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}
#endif
