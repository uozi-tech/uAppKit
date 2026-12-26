#if canImport(AppKit)
import AppKit
import SwiftUI

/// `UDButton` 的 AppKit 版：五种风格，外观与尺寸一致。
///
/// ```swift
/// let save = UDButtonView("保存") { model.save() }
/// save.keyEquivalent = "\r"
/// ```
///
/// 按钮文字就是 `NSButton.title`；快捷键用 `keyEquivalent`，对应 SwiftUI 的 `.keyboardShortcut`。
public final class UDButtonView: UDNativeButton {
    public typealias Style = UDButtonKind

    public var style: Style { didSet { if style != oldValue { contentChanged() } } }
    public var systemImage: String? { didSet { if systemImage != oldValue { contentChanged() } } }
    /// 按钮内尾部的键位提示（如 "esc"、"⌘↵"），只显示，不注册快捷键。
    public var trailingHint: String? { didSet { if trailingHint != oldValue { contentChanged() } } }
    /// 视觉高度；`link` 忽略。
    public var visualHeight: CGFloat { didSet { if visualHeight != oldValue { contentChanged() } } }
    /// 进行中：前置转子、按下无效。文案由调用方切换（「创建中…」）。
    public var isLoading: Bool {
        didSet {
            guard isLoading != oldValue else { return }
            updateSpinner()
            contentChanged()
        }
    }
    /// 允许被约束拉宽（表单底部的整宽主按钮）；默认抱紧内容。
    public var fillsWidth: Bool { didSet { updateHugging() } }

    private var spinner: UDSpokeSpinnerView?

    public init(_ title: String, style: Style = .primary, systemImage: String? = nil, trailingHint: String? = nil,
                height: CGFloat = 32, isLoading: Bool = false, fillsWidth: Bool = false,
                onPress: (() -> Void)? = nil) {
        self.style = style
        self.systemImage = systemImage
        self.trailingHint = trailingHint
        self.visualHeight = height
        self.isLoading = isLoading
        self.fillsWidth = fillsWidth
        super.init()
        self.title = title
        self.onPress = onPress
        allowTextCompression()
        updateHugging()
        updateSpinner()
    }

    public override var title: String { didSet { if title != oldValue { contentChanged() } } }

    override var blocksAction: Bool { isLoading }

    private func updateHugging() {
        setContentHuggingPriority(fillsWidth ? .init(1) : .defaultHigh, for: .horizontal)
    }

    // MARK: - 尺寸

    private static let spacing: CGFloat = 6
    private static let hintFont = UDNSFont.mono(10.5, weight: .medium)
    private static let hintPadding = CGSize(width: 5, height: 1.5)

    private var textFont: NSFont { style == .link ? UDNSFont.font(11.5, weight: .medium) : UDNSFont.control }
    private var horizontalPadding: CGFloat { style == .link ? 2 : 14 }

    /// 前置转子 / 图标占的尺寸。
    private var leadingSize: CGSize? {
        if isLoading { return CGSize(width: UDSpokeSpinnerView.side, height: UDSpokeSpinnerView.side) }
        return systemImage.map { UDNativeDrawing.symbolSize($0, size: textFont.pointSize, weight: .medium) }
    }

    private var hintSize: CGSize? {
        trailingHint.map {
            CGSize(width: UDPanelNativeStyle.textWidth(UFormat.shortcut($0), font: Self.hintFont) + Self.hintPadding.width * 2,
                   height: UDPanelNativeStyle.singleLineHeight(Self.hintFont) + Self.hintPadding.height * 2)
        }
    }

    /// 除标题外的内容宽度（含间距）。
    private var accessoryWidth: CGFloat {
        (leadingSize.map { $0.width + Self.spacing } ?? 0) + (hintSize.map { $0.width + Self.spacing + 1 } ?? 0)
    }

    override var contentSize: CGSize {
        let width = UDPanelNativeStyle.textWidth(title, font: textFont) + accessoryWidth + horizontalPadding * 2
        guard style == .link else { return CGSize(width: width, height: visualHeight) }
        let content = max(UDPanelNativeStyle.singleLineHeight(textFont), leadingSize?.height ?? 0, hintSize?.height ?? 0)
        return CGSize(width: width, height: content + 4)
    }

    public override var baselineOffsetFromBottom: CGFloat {
        contentSize.height / 2 - UDPanelNativeStyle.singleLineHeight(textFont) / 2 - textFont.descender
    }

    /// 被拉高时底色不跟着变高，仍按自己的高度居中。
    private var visualRect: CGRect {
        let height = min(contentSize.height, bounds.height)
        return CGRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
    }

    override var shapePath: CGPath { UDNativeDrawing.roundedPath(visualRect, radius: UD.Radius.md) }

    // MARK: - 绘制

    /// 内容整体居中；宽度不够时只截标题。
    private var contentLayout: (start: CGFloat, titleWidth: CGFloat) {
        let available = max(bounds.width - horizontalPadding * 2 - accessoryWidth, 0)
        let natural = UDPanelNativeStyle.textWidth(title, font: textFont)
        // 图标宽度带小数，加减之后可能差一点点；按差一点点的宽度画就会平白截成「添加…」。
        let titleWidth = available > natural - 1 ? natural : available
        return ((bounds.width - titleWidth - accessoryWidth) / 2, titleWidth)
    }

    override func drawContent() {
        let palette = style.palette(enabled: isEnabled, hovering: showsHover, pressed: showsPressed)
        let foreground = NSColor(palette.foreground)
        if style != .link { UDNativeDrawing.fill(shapePath, NSColor(palette.background)) }

        let midY = bounds.midY
        var (x, titleWidth) = contentLayout
        if let leadingSize {
            if !isLoading, let systemImage {
                UDNativeDrawing.symbol(systemImage, size: textFont.pointSize, weight: .medium, color: foreground,
                                       center: CGPoint(x: leadingX(x, width: leadingSize.width) + leadingSize.width / 2, y: midY))
            }
            x += leadingSize.width + Self.spacing
        }
        UDPanelNativeStyle.drawSingleLine(title, font: textFont, color: foreground,
                                          x: leadingX(x, width: titleWidth), width: titleWidth, centerY: midY)
        x += titleWidth + Self.spacing + 1

        if let trailingHint, let hintSize {
            let cap = CGRect(x: leadingX(x, width: hintSize.width), y: midY - hintSize.height / 2,
                             width: hintSize.width, height: hintSize.height)
            UDNativeDrawing.withOpacity(0.9) {
                UDNativeDrawing.fill(UDNativeDrawing.roundedPath(cap, radius: 4), NSColor(Color.primary.opacity(0.14)))
                UDPanelNativeStyle.drawSingleLine(UFormat.shortcut(trailingHint), font: Self.hintFont, color: foreground,
                                                  x: cap.minX + Self.hintPadding.width,
                                                  width: cap.width - Self.hintPadding.width * 2, centerY: midY)
            }
        }
    }

    // MARK: - 转子

    private func updateSpinner() {
        if isLoading, spinner == nil {
            let view = UDSpokeSpinnerView()
            addSubview(view)
            spinner = view
        } else if !isLoading {
            spinner?.removeFromSuperview()
            spinner = nil
        }
        needsLayout = true
    }

    override func refresh() {
        super.refresh()
        needsLayout = true
        spinner?.color = NSColor(style.spinnerTint)
    }

    public override func layout() {
        super.layout()
        let side = UDSpokeSpinnerView.side
        spinner?.frame = CGRect(x: leadingX(contentLayout.start, width: side), y: (bounds.height - side) / 2,
                                width: side, height: side)
    }
}

/// 按钮里的迷你转子：系统菊花的样子，颜色可调（`NSProgressIndicator` 不能着色）。
/// 动画全在 Core Animation，主线程不参与（理由见 `UDMotion.swift`）。
final class UDSpokeSpinnerView: NSView {
    /// 占位边长，同 SwiftUI 版里的 mini `ProgressView`；画出来是它的 0.7 倍。
    static let side: CGFloat = 10
    private static let spokes = 8
    private static let period: TimeInterval = 0.8

    var color: NSColor = .labelColor { didSet { applyColor() } }

    private let replicator = CAReplicatorLayer()
    private let spoke = CALayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        let drawn = Self.side * 0.7
        replicator.instanceCount = Self.spokes
        replicator.instanceDelay = Self.period / Double(Self.spokes)
        replicator.instanceTransform = CATransform3DMakeRotation(-2 * .pi / CGFloat(Self.spokes), 0, 0, 1)
        replicator.bounds = CGRect(x: 0, y: 0, width: drawn, height: drawn)
        spoke.bounds = CGRect(x: 0, y: 0, width: 1, height: drawn * 0.28)
        spoke.cornerRadius = 0.5
        spoke.position = CGPoint(x: drawn / 2, y: drawn - spoke.bounds.height / 2)
        spoke.opacity = 0.25
        replicator.addSublayer(spoke)
        layer?.addSublayer(replicator)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        replicator.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyColor()
        guard window != nil else { return }
        // 离开窗口时 CA 会丢掉动画，每次入窗重挂。
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0.25
        fade.duration = Self.period
        fade.repeatCount = .infinity
        spoke.add(fade, forKey: "udesignkit.spokes")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            spoke.backgroundColor = color.cgColor
            CATransaction.commit()
        }
    }
}
#endif
