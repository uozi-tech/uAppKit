#if canImport(AppKit)
import AppKit
import SwiftUI

// MARK: - 分段控件

/// `UDSegmented` 的 AppKit 版。
///
/// 代码里给 `selection` 赋值不触发 `onChange`；用户点另一段才触发，点已选中的那段不触发。
/// 对辅助功能是一组单选按钮，组名用 `setAccessibilityLabel(_:)` 给。
public final class UDSegmentedView<Value: Hashable>: NSView, UDSelfSizing {
    public typealias Option = (value: Value, label: String)

    public var selection: Value { didSet { if selection != oldValue { syncSelection() } } }
    public var options: [Option] { didSet { rebuild() } }
    /// 用户选了另一段。
    public var onChange: ((Value) -> Void)?
    /// 撑满给定宽度；默认按内容收紧。
    public var fillsWidth: Bool { didSet { updateHugging() } }
    public var isEnabled = true { didSet { segments.forEach { $0.isEnabled = isEnabled } } }

    /// 给出符号名的那段只画图标，文字进悬停提示和读屏名字。工具条变窄时用。
    public var symbol: ((Value) -> String?)? { didSet { rebuild() } }

    private let font: NSFont
    private let height: CGFloat
    private var segments: [UDSegmentButton] = []
    /// 各段想要的宽。量文字不便宜，换选项时才重量。
    private var idealWidths: [CGFloat] = []
    private var inset: CGFloat { height < 30 ? 2 : 3 }

    /// - Parameter height: 工具条里传 24，和旁边的图标钮等高。
    public init(selection: Value, options: [Option], font: NSFont = UDNSFont.font(12, weight: .medium), height: CGFloat = 30,
                fillsWidth: Bool = false, onChange: ((Value) -> Void)? = nil) {
        self.selection = selection
        self.options = options
        self.font = font
        self.height = height
        self.fillsWidth = fillsWidth
        self.onChange = onChange
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setContentCompressionResistancePriority(UDNativeLayout.textCompression, for: .horizontal)
        setContentHuggingPriority(.defaultHigh, for: .vertical)
        updateHugging()
        rebuild()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private func updateHugging() {
        setContentHuggingPriority(fillsWidth ? .init(1) : .defaultHigh, for: .horizontal)
    }

    private func rebuild() {
        segments.forEach { $0.removeFromSuperview() }
        segments = options.map { option in
            let segment = UDSegmentButton(option.label, font: font, height: height - inset * 2, symbol: symbol?(option.value))
            segment.isEnabled = isEnabled
            segment.onPress = { [weak self] in self?.pick(option.value) }
            addSubview(segment)
            return segment
        }
        idealWidths = segments.map(\.contentSize.width)
        syncSelection()
        invalidateIntrinsicContentSize()
        notifyManualParent()
        needsLayout = true
    }

    private func syncSelection() {
        for (segment, option) in zip(segments, options) { segment.isSelected = option.value == selection }
    }

    private func pick(_ value: Value) {
        guard value != selection else { return }
        selection = value
        onChange?(value)
    }

    // MARK: 布局

    public override var isFlipped: Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: idealWidths.reduce(inset * 2, +), height: height)
    }

    public override func layout() {
        super.layout()
        let inner = height - inset * 2
        let widths = UDSegmentLayout.widths(ideal: idealWidths, total: bounds.width - inset * 2)
        var x = inset
        for (segment, width) in zip(segments, widths) {
            let originX = userInterfaceLayoutDirection == .rightToLeft ? bounds.width - x - width : x
            segment.frame = CGRect(x: originX, y: bounds.midY - inner / 2, width: width, height: inner)
            x += width
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        let box = CGRect(x: 0, y: bounds.midY - height / 2, width: bounds.width, height: height)
        UDNativeDrawing.fill(UDNativeDrawing.roundedPath(box, radius: height < 30 ? 7 : 9), NSColor(UD.uw04))
    }
}

/// 分段宽度：能等分就等分；某段内容更宽就让它按内容宽，其余再等分；
/// 总宽不够时只压最宽的几段，短的保持完整。
enum UDSegmentLayout {
    static func widths(ideal: [CGFloat], total: CGFloat) -> [CGFloat] {
        let total = max(total, 0)
        let fits = ideal.reduce(0, +) <= total
        var widths = [CGFloat](repeating: 0, count: ideal.count)
        var remaining = total
        var left = ideal.count
        // 放得下时从最宽的分起、不够均分值的补到均分；放不下时从最窄的分起、超过均分值的压到均分。
        for index in ideal.indices.sorted(by: { fits ? ideal[$0] > ideal[$1] : ideal[$0] < ideal[$1] }) {
            let share = remaining / CGFloat(left)
            widths[index] = fits ? max(share, ideal[index]) : min(share, ideal[index])
            remaining -= widths[index]
            left -= 1
        }
        return widths
    }
}

final class UDSegmentButton: UDNativeButton {
    var isSelected = false { didSet { if isSelected != oldValue { refresh() } } }
    private let labelFont: NSFont
    private let height: CGFloat
    private let symbol: String?

    init(_ title: String, font: NSFont, height: CGFloat, symbol: String?) {
        labelFont = font
        self.height = height
        self.symbol = symbol
        super.init()
        self.title = title
        if symbol != nil { toolTip = title }
        setAccessibilityRole(.radioButton)
    }

    override func accessibilityValue() -> Any? { isSelected ? 1 : 0 }

    override var contentSize: CGSize {
        if symbol != nil { return CGSize(width: 26, height: height) }
        let text = UDPanelNativeStyle.textWidth(title, font: labelFont)
        return CGSize(width: height < 24 ? max(text + 20, 40) : max(text + 32, 56), height: height)
    }

    override var contentOpacity: CGFloat { isEnabled ? 1 : UDPlainButtonStyle.disabledOpacity }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: height < 24 ? 5 : 6) }

    override func drawContent() {
        if isSelected {
            // 中性浮起底 + 一点接触阴影。
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            // CG 的阴影偏移不随翻转坐标系走，向下是负。
            context.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 2,
                              color: NSColor.black.withAlphaComponent(0.08).cgColor)
            UDNativeDrawing.fill(shapePath, NSColor(UDSegmentedPalette.selected))
            context.restoreGState()
        } else if showsHover {
            UDNativeDrawing.fill(shapePath, NSColor(UDSegmentedPalette.hover))
        }
        if let symbol {
            UDNativeDrawing.symbol(symbol, size: 11, weight: .medium, color: NSColor(isSelected ? UD.text : UD.text3), center: CGPoint(x: bounds.midX, y: bounds.midY))
            return
        }
        let width = min(UDPanelNativeStyle.textWidth(title, font: labelFont), max(bounds.width - 8, 0))
        UDPanelNativeStyle.drawSingleLine(title, font: labelFont, color: NSColor(isSelected ? UD.text : UD.text3),
                                          x: bounds.midX - width / 2, width: width, centerY: bounds.midY)
    }
}

// MARK: - 步进器

/// `UDStepper` 的 AppKit 版：左减右加的连体胶囊，到边界的一侧置灰。当前数值由调用方在旁边显示。
/// 代码里给 `value` 赋值不触发 `onChange`。
public final class UDStepperView<Value: Strideable>: NSView {
    public var value: Value { didSet { syncHalves() } }
    public var range: ClosedRange<Value> { didSet { syncHalves() } }
    public var step: Value.Stride
    public var onChange: ((Value) -> Void)?
    public var isEnabled = true {
        didSet {
            alphaValue = isEnabled ? 1 : 0.45
            syncHalves()
        }
    }

    private let minus = UDStepperHalf(systemImage: "minus")
    private let plus = UDStepperHalf(systemImage: "plus")

    public init(value: Value, in range: ClosedRange<Value>, step: Value.Stride = 1, onChange: ((Value) -> Void)? = nil) {
        self.value = value
        self.range = range
        self.step = step
        self.onChange = onChange
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = UD.Radius.md
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        setContentHuggingPriority(.defaultHigh, for: .vertical)
        minus.onPress = { [weak self] in self?.advance(-1) }
        plus.onPress = { [weak self] in self?.advance(1) }
        addSubview(minus)
        addSubview(plus)
        syncHalves()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private func syncHalves() {
        minus.isEnabled = isEnabled && value > range.lowerBound
        plus.isEnabled = isEnabled && value < range.upperBound
    }

    private func advance(_ direction: Int) {
        let next = value.advanced(by: direction > 0 ? step : -step)
        value = min(max(next, range.lowerBound), range.upperBound)
        onChange?(value)
    }

    public override var isFlipped: Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }
    public override var intrinsicContentSize: NSSize { NSSize(width: UDStepperHalf.width * 2 + 1, height: 28) }

    public override func layout() {
        super.layout()
        let halves = userInterfaceLayoutDirection == .rightToLeft ? [plus, minus] : [minus, plus]
        let width = (bounds.width - 1) / 2
        halves[0].frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        halves[1].frame = CGRect(x: width + 1, y: 0, width: width, height: bounds.height)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        NSColor(UD.uw04).setFill()
        bounds.fill(using: .sourceOver)
        NSColor(UD.border).setFill()
        CGRect(x: (bounds.width - 1) / 2, y: 6, width: 1, height: max(bounds.height - 12, 0)).fill(using: .sourceOver)
    }
}

final class UDStepperHalf: UDNativeButton {
    static let width: CGFloat = 30
    private let systemImage: String

    init(systemImage: String) {
        self.systemImage = systemImage
        super.init()
        setAccessibilityLabel(NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)?.accessibilityDescription)
    }

    override var contentSize: CGSize { CGSize(width: Self.width, height: 28) }
    override var shapePath: CGPath { CGPath(rect: bounds, transform: nil) }

    override func drawContent() {
        let active = showsHover || showsPressed
        if active { UDNativeDrawing.fill(shapePath, NSColor(showsPressed ? UD.uw06 : UD.uw05)) }
        UDNativeDrawing.symbol(systemImage, size: 11, weight: .semibold,
                               color: NSColor(!isEnabled ? UD.text4 : (active ? UD.text : UD.text2)),
                               center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

// MARK: - 滑块

/// `UDSlider` 的 AppKit 版。宽度由约束决定，高 20。
///
/// 代码里给 `value` 赋值不触发 `onChange`；拖动、方向键和 VoiceOver 增减才触发。
public final class UDSliderView: NSControl {
    public var value: Double { didSet { if value != oldValue { needsDisplay = true } } }
    public var range: ClosedRange<Double> { didSet { needsDisplay = true } }
    /// 吸附步长；nil 连续取值。
    public var step: Double?
    /// 轨道下方的刻度点数。
    public var ticks: Int { didSet { needsDisplay = true } }
    /// 填充色；nil 用当前强调色并跟随切换。
    public var tint: NSColor? { didSet { needsDisplay = true } }
    /// 右侧的数值文字，VoiceOver 也读它。
    public var valueLabel: ((Double) -> String)? { didSet { needsDisplay = true } }
    public var onChange: ((Double) -> Void)?

    private static let knob: CGFloat = 20
    private static let labelWidth: CGFloat = 52
    private static let labelSpacing: CGFloat = 12

    public init(value: Double, in range: ClosedRange<Double> = 0...1, step: Double? = nil, ticks: Int = 0,
                tint: NSColor? = nil, accessibilityName: String? = nil, valueLabel: ((Double) -> String)? = nil,
                onChange: ((Double) -> Void)? = nil) {
        self.value = value
        self.range = range
        self.step = step
        self.ticks = ticks
        self.tint = tint
        self.valueLabel = valueLabel
        self.onChange = onChange
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(accessibilityName)
        setContentHuggingPriority(.init(1), for: .horizontal)
        setContentHuggingPriority(.defaultHigh, for: .vertical)
        UDAccentRefresh.shared.add(self)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    // MARK: 几何

    private var isRTL: Bool { userInterfaceLayoutDirection == .rightToLeft }

    private var trackRect: CGRect {
        let reserved = valueLabel == nil ? 0 : Self.labelWidth + Self.labelSpacing
        return CGRect(x: isRTL ? reserved : 0, y: bounds.midY - Self.knob / 2,
                      width: max(bounds.width - reserved, Self.knob), height: Self.knob)
    }

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        return span > 0 ? min(max((value - range.lowerBound) / span, 0), 1) : 0
    }

    private var knobRect: CGRect {
        let travel = trackRect.width - Self.knob
        return CGRect(x: trackRect.minX + travel * (isRTL ? 1 - fraction : fraction), y: trackRect.minY,
                      width: Self.knob, height: Self.knob)
    }

    /// 旋钮中心落在 `x` 时的取值，已吸附到步长。
    func value(at x: CGFloat) -> Double {
        let travel = trackRect.width - Self.knob
        guard travel > 0 else { return value }
        let raw = min(max((x - trackRect.minX - Self.knob / 2) / travel, 0), 1)
        return snapped(range.lowerBound + (isRTL ? 1 - raw : raw) * (range.upperBound - range.lowerBound))
    }

    private func snapped(_ raw: Double) -> Double {
        var result = raw
        if let step, step > 0 {
            result = range.lowerBound + ((raw - range.lowerBound) / step).rounded() * step
        }
        return min(max(result, range.lowerBound), range.upperBound)
    }

    // MARK: 交互

    private func setByUser(_ newValue: Double) {
        guard isEnabled, newValue != value else { return }
        value = newValue
        onChange?(newValue)
    }

    /// 键盘与 VoiceOver 的一档：有步长按步长，没有按全程 1/20。
    private func nudge(_ direction: Double) -> Bool {
        let span = range.upperBound - range.lowerBound
        let unit = step.flatMap { $0 > 0 ? $0 : nil } ?? span / 20
        guard isEnabled, span > 0 else { return false }
        setByUser(min(max(value + direction * unit, range.lowerBound), range.upperBound))
        return true
    }

    public override func mouseDown(with event: NSEvent) { drag(event) }
    public override func mouseDragged(with event: NSEvent) { drag(event) }

    private func drag(_ event: NSEvent) {
        setByUser(value(at: convert(event.locationInWindow, from: nil).x))
    }

    // 和系统滑块一样，只在「全键盘操控」打开时才接收焦点。
    public override var acceptsFirstResponder: Bool { isEnabled && NSApp.isFullKeyboardAccessEnabled }

    public override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .rightArrow: _ = nudge(isRTL ? -1 : 1)
        case .leftArrow: _ = nudge(isRTL ? 1 : -1)
        case .upArrow: _ = nudge(1)
        case .downArrow: _ = nudge(-1)
        default: super.keyDown(with: event)
        }
    }

    public override var isEnabled: Bool { didSet { needsDisplay = true } }

    // MARK: 辅助功能

    public override func accessibilityValue() -> Any? { value }
    public override func accessibilityValueDescription() -> String? { valueLabel?(value) }
    public override func accessibilityMinValue() -> Any? { range.lowerBound }
    public override func accessibilityMaxValue() -> Any? { range.upperBound }
    public override func isAccessibilityEnabled() -> Bool { isEnabled }
    public override func accessibilityPerformIncrement() -> Bool { nudge(1) }
    public override func accessibilityPerformDecrement() -> Bool { nudge(-1) }

    // MARK: 绘制

    public override var isFlipped: Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }
    public override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.knob) }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override var focusRingMaskBounds: NSRect { knobRect }
    public override func drawFocusRingMask() {
        UDNativeDrawing.fill(CGPath(ellipseIn: knobRect, transform: nil), .black)
    }

    private func capsule(_ rect: CGRect) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
    }

    public override func draw(_ dirtyRect: NSRect) {
        UDNativeDrawing.withOpacity(isEnabled ? 1 : 0.45, drawContent)
    }

    private func drawContent() {
        let knob = knobRect
        let track = CGRect(x: trackRect.minX, y: trackRect.midY - 2, width: trackRect.width, height: 4)
        UDNativeDrawing.fill(capsule(track), NSColor(UD.uw05))
        if fraction > 0 {
            let filled = isRTL ? CGRect(x: knob.midX, y: track.minY, width: track.maxX - knob.midX, height: 4)
                : CGRect(x: track.minX, y: track.minY, width: knob.midX - track.minX, height: 4)
            UDNativeDrawing.fill(capsule(filled), tint ?? NSColor(UD.accent))
        }
        for index in 0..<max(ticks, 0) {
            let position = ticks > 1 ? CGFloat(index) / CGFloat(ticks - 1) : 0
            let x = trackRect.minX + Self.knob / 2 + (trackRect.width - Self.knob) * position
            UDNativeDrawing.fill(CGPath(ellipseIn: CGRect(x: x - 1, y: trackRect.midY + 7, width: 2, height: 2), transform: nil),
                                 NSColor(UD.text4))
        }
        UDNativeDrawing.knob(knob)
        if let valueLabel {
            UDPanelNativeStyle.drawSingleLine(valueLabel(value), font: UDNSFont.mono(12), color: NSColor(UD.text2),
                                              x: isRTL ? 0 : bounds.width - Self.labelWidth, width: Self.labelWidth,
                                              centerY: bounds.midY, alignment: isRTL ? .left : .right)
        }
    }
}
#endif
