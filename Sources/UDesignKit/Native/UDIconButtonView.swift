#if canImport(AppKit)
import AppKit
import SwiftUI

/// `UDIconButton` 的 AppKit 版：纯图标钮。
///
/// 纯图标钮没有文字，VoiceOver 读的名字用 `accessibilityName` 给（如「复制 SQL」）；不给时读符号自带的描述。
public class UDIconButtonView: UDNativeButton {
    public typealias Style = UDIconButtonKind

    public var systemImage: String { didSet { if systemImage != oldValue { iconChanged() } } }
    public var side: CGFloat { didSet { if side != oldValue { iconChanged() } } }
    public var style: Style { didSet { if style != oldValue { refresh() } } }
    /// 图标笔画粗细；单独站着、显得单薄的图标可用 `.medium`。
    public var weight: NSFont.Weight { didSet { if weight != oldValue { iconChanged() } } }
    public var accessibilityName: String? { didSet { updateAccessibilityName() } }
    /// 图标原地匀速旋转（刷新进行中）；停下时把当前这一圈转完。「减弱动态效果」打开时不转，改为半透明。
    public var isSpinning: Bool { didSet { if isSpinning != oldValue { spinningChanged() } } }

    private typealias Spin = UDSpinningIcon<EmptyView>
    private var spinStart: Date?
    private var stopTask: Task<Void, Never>?
    private var spinView: UDSpinningHostView?
    private let spinIcon = UDSpinningSymbolView()

    public init(systemImage: String, side: CGFloat = 28, style: Style = .plain, weight: NSFont.Weight = .regular,
                isSpinning: Bool = false, accessibilityName: String? = nil, onPress: (() -> Void)? = nil) {
        self.systemImage = systemImage
        self.side = side
        self.style = style
        self.weight = weight
        self.isSpinning = isSpinning
        self.accessibilityName = accessibilityName
        super.init()
        self.onPress = onPress
        updateAccessibilityName()
        USymbolMetrics.prepare(systemImage, weight: symbolWeight)
        if isSpinning { spinningChanged() }
    }

    override var contentSize: CGSize { CGSize(width: side, height: side) }

    private var squareRect: CGRect {
        CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    }

    override var shapePath: CGPath {
        UDNativeDrawing.roundedPath(squareRect, radius: UDIconButtonKind.cornerRadius(size: side))
    }

    private var pointSize: CGFloat { UDIconButtonKind.glyphPointSize(size: side) }
    private var symbolWeight: Font.Weight { USymbolMetrics.fontWeight(weight) }

    override func drawContent() {
        let palette = style.palette(enabled: isEnabled, hovering: showsHover, pressed: showsPressed)
        let foreground = NSColor(palette.foreground)
        UDNativeDrawing.fill(shapePath, NSColor(palette.background))
        guard spinView == nil else {
            spinIcon.color = foreground
            return
        }
        UDNativeDrawing.withOpacity(isSpinning ? 0.5 : 1) {
            // 图标框比字号大 1pt，见 `UDIconButton`。
            UDNativeDrawing.boxedSymbol(systemImage, size: pointSize, weight: symbolWeight, box: pointSize + 1,
                                        color: foreground, center: CGPoint(x: bounds.midX, y: bounds.midY))
        }
    }

    private func updateAccessibilityName() {
        setAccessibilityLabel(accessibilityName
            ?? NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)?.accessibilityDescription)
    }

    private func iconChanged() {
        updateAccessibilityName()
        contentChanged()
        needsLayout = true
        if spinStart != nil { showSpin(stopAt: nil) }
    }

    // MARK: - 旋转

    private func spinningChanged() {
        stopTask?.cancel()
        stopTask = nil
        if isSpinning {
            // 收尾那一圈里又开始转：接着转，不重新起步。
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                spinStart = spinStart ?? Date()
                showSpin(stopAt: nil)
            }
        } else if let spinStart {
            let stopAt = Spin.stopDate(start: spinStart, now: Date())
            showSpin(stopAt: stopAt)
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(stopAt.timeIntervalSinceNow, 0)))
                if !Task.isCancelled { self?.endSpin() }
            }
        }
        refresh()
    }

    private func showSpin(stopAt: Date?) {
        guard let spinStart,
              let fit = USymbolMetrics.fitted(systemImage, size: pointSize, weight: symbolWeight, box: pointSize + 1)
        else { return }
        spinIcon.symbol = .init(name: systemImage, size: pointSize, weight: symbolWeight, box: pointSize + 1)
        let host = spinView ?? UDSpinningHostView(content: spinIcon)
        if spinView == nil {
            addSubview(host)
            spinView = host
        }
        // 承载视图四周各留一点边，墨迹偏移和旋转时不会被裁；轴心按留边后的尺寸换算。
        let inset = UDSpinningSymbolView.inset
        let size = CGSize(width: fit.frame.width + inset * 2, height: fit.frame.height + inset * 2)
        host.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                            width: size.width, height: size.height)
        let anchor = USymbolMetrics.rotationAnchor(systemImage, weight: symbolWeight) ?? .center
        host.configure(anchor: UnitPoint(x: (anchor.x * fit.frame.width + inset) / size.width,
                                         y: (anchor.y * fit.frame.height + inset) / size.height),
                       spinStart: spinStart, stopAt: stopAt, period: Spin.period)
    }

    private func endSpin() {
        spinView?.tearDown()
        spinView?.removeFromSuperview()
        spinView = nil
        spinStart = nil
        refresh()
    }

    public override func layout() {
        super.layout()
        if let spinView {
            spinView.setFrameOrigin(CGPoint(x: bounds.midX - spinView.frame.width / 2,
                                            y: bounds.midY - spinView.frame.height / 2))
        }
    }
}

/// `UDRefreshButton` 的 AppKit 版：刷新进行中时箭头自己转圈，期间再按不触发。
public final class UDRefreshButtonView: UDIconButtonView {
    public var isRefreshing: Bool {
        get { isSpinning }
        set { isSpinning = newValue }
    }

    public init(isRefreshing: Bool = false, side: CGFloat = 28, accessibilityName: String? = nil,
                onPress: (() -> Void)? = nil) {
        super.init(systemImage: "arrow.clockwise", side: side, isSpinning: isRefreshing,
                   accessibilityName: accessibilityName, onPress: onPress)
    }

    // 只拦动作，悬停反馈照旧（同 SwiftUI 版）。
    public override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        isRefreshing ? false : super.sendAction(action, to: target)
    }
}

/// 转圈期间代替按钮自己画图标的小视图。
private final class UDSpinningSymbolView: NSView {
    struct Symbol: Equatable {
        let name: String
        let size: CGFloat
        let weight: Font.Weight
        let box: CGFloat
    }

    static let inset: CGFloat = 2

    var symbol: Symbol? { didSet { if symbol != oldValue { needsDisplay = true } } }
    var color: NSColor = .labelColor { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let symbol else { return }
        UDNativeDrawing.boxedSymbol(symbol.name, size: symbol.size, weight: symbol.weight, box: symbol.box,
                                    color: color, center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

/// `UDGlyphButton` 的 AppKit 版：吃 `UIconRef`（品牌自绘图标或 SF 符号）的图标钮。
/// `help` 同时是悬停提示和 VoiceOver 名字。
public final class UDGlyphButtonView: UDNativeButton {
    public var icon: UIconRef { didSet { if icon != oldValue { refresh() } } }
    public var visualSize: CGSize { didSet { if visualSize != oldValue { contentChanged() } } }
    public var iconSize: CGFloat { didSet { refresh() } }
    public var radius: CGFloat { didSet { refresh() } }
    /// 选中：`tint` 淡底 + `tint` 图标。
    public var isActive: Bool {
        didSet {
            setAccessibilitySelected(isActive)
            refresh()
        }
    }
    /// 选中色；nil 用当前强调色并跟随切换。
    public var tint: NSColor? { didSet { refresh() } }
    public var activeFillOpacity: CGFloat { didSet { refresh() } }
    public var help: String { didSet { updateHelp() } }

    public init(icon: UIconRef, size: CGSize = CGSize(width: 24, height: 22), iconSize: CGFloat = 13,
                radius: CGFloat = 6, isActive: Bool = false, tint: NSColor? = nil, activeFillOpacity: CGFloat = 0.14,
                help: String = "", onPress: (() -> Void)? = nil) {
        self.icon = icon
        self.visualSize = size
        self.iconSize = iconSize
        self.radius = radius
        self.isActive = isActive
        self.tint = tint
        self.activeFillOpacity = activeFillOpacity
        self.help = help
        super.init()
        self.onPress = onPress
        setAccessibilitySelected(isActive)
        updateHelp()
    }

    private func updateHelp() {
        toolTip = help.isEmpty ? nil : help
        setAccessibilityLabel(help.isEmpty ? nil : help)
    }

    override var contentSize: CGSize { visualSize }
    override var contentOpacity: CGFloat { isEnabled ? 1 : UDPlainButtonStyle.disabledOpacity }

    override var shapePath: CGPath {
        let rect = CGRect(x: bounds.midX - visualSize.width / 2, y: bounds.midY - visualSize.height / 2,
                          width: visualSize.width, height: visualSize.height)
        return UDNativeDrawing.roundedPath(rect, radius: radius)
    }

    override func drawContent() {
        let tint = tint ?? NSColor(UD.accentInk)
        if isActive {
            UDNativeDrawing.withOpacity(activeFillOpacity) { UDNativeDrawing.fill(shapePath, tint) }
        } else if showsHover {
            UDNativeDrawing.fill(shapePath, NSColor(UD.panelHover))
        }
        UDNativeDrawing.icon(icon, size: iconSize, color: isActive ? tint : NSColor(showsHover ? UD.text : UD.text3),
                             center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

/// 图标导航轨里的一格：选中 = 实心符号 + 强调色 + 选中底；未选中 = 描边符号，悬停才有底。
///
/// `title` 是读屏名字；带快捷键的悬停提示用 `toolTip` 给。
public final class UDRailButtonView: UDNativeButton {
    public var isSelected: Bool {
        didSet {
            guard isSelected != oldValue else { return }
            setAccessibilitySelected(isSelected)
            refresh()
        }
    }

    private let symbol: String
    private let selectedSymbol: String

    public init(_ title: String, symbol: String, selectedSymbol: String? = nil, isSelected: Bool = false, onPress: (() -> Void)? = nil) {
        self.symbol = symbol
        self.selectedSymbol = selectedSymbol ?? symbol
        self.isSelected = isSelected
        super.init()
        self.onPress = onPress
        setAccessibilityLabel(title)
        setAccessibilitySelected(isSelected)
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] { setContentCompressionResistancePriority(.required, for: axis) }
    }

    private static var side: CGFloat { UD.Layout.railButton }

    override var contentSize: CGSize { CGSize(width: Self.side, height: Self.side) }
    override var shapePath: CGPath {
        UDNativeDrawing.roundedPath(CGRect(x: bounds.midX - Self.side / 2, y: bounds.midY - Self.side / 2, width: Self.side, height: Self.side), radius: 8)
    }

    override func drawContent() {
        if isEnabled, isSelected || showsHover { UDNativeDrawing.fill(shapePath, NSColor(isSelected ? UD.rowSelected : UD.panelHover)) }
        let color = !isEnabled ? UD.text4 : isSelected ? UD.accentInk : UD.text3
        UDNativeDrawing.boxedSymbol(isSelected ? selectedSymbol : symbol, size: 15, weight: .regular, box: 17, color: NSColor(color),
                                          center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}
#endif
