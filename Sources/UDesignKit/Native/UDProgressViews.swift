#if canImport(AppKit)
import AppKit
import SwiftUI

/// `UDLinearBar` 的 AppKit 版：确定进度的横条。宽度由约束决定。
public final class UDLinearBarView: NSView {
    /// 0...1，超出会夹住。
    public var progress: Double { didSet { if progress != oldValue { needsDisplay = true } } }
    /// nil 用当前强调色并跟随切换。
    public var tint: NSColor? { didSet { needsDisplay = true } }
    private let height: CGFloat

    public init(progress: Double = 0, tint: NSColor? = nil, height: CGFloat = 6) {
        self.progress = progress
        self.tint = tint
        self.height = height
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setContentHuggingPriority(.init(1), for: .horizontal)
        UDAccentRefresh.shared.add(self)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private var clamped: Double { min(max(progress, 0), 1) }

    public override func accessibilityValue() -> Any? { clamped }
    public override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        let track = CGRect(x: 0, y: bounds.midY - height / 2, width: bounds.width, height: height)
        func capsule(_ rect: CGRect) -> CGPath {
            let radius = min(rect.width, rect.height) / 2
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        UDNativeDrawing.fill(capsule(track), NSColor(UD.uw05))
        var filled = track
        filled.size.width *= clamped
        guard filled.width > 0 else { return }
        if userInterfaceLayoutDirection == .rightToLeft { filled.origin.x = track.maxX - filled.width }
        UDNativeDrawing.fill(capsule(filled), tint ?? NSColor(UD.accentInk))
    }
}

/// `UDIndeterminateBar` 的 AppKit 版：一截滑块来回跑，表示正在进行。宽度由约束决定。
/// 「减弱动态效果」打开时滑块静置居中。动画在 Core Animation 里跑，主线程不参与。
public final class UDIndeterminateBarView: NSView {
    private let height: CGFloat
    private let slider = UDMotionView(frame: .zero)

    public init(height: CGFloat = 4) {
        self.height = height
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = height / 2
        layer?.masksToBounds = true
        addSubview(slider)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setContentHuggingPriority(.init(1), for: .horizontal)
        setContentHuggingPriority(.defaultHigh, for: .vertical)
        UDAccentRefresh.shared.add(self)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

    public override func layout() {
        super.layout()
        let width = bounds.width * 0.4
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        slider.frame = still ? CGRect(x: (bounds.width - width) / 2, y: 0, width: width, height: bounds.height) : bounds
        configure(width: width, still: still)
    }

    private func configure(width: CGFloat, still: Bool) {
        guard width > 0 else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            slider.configure(content: .fill(cornerRadius: nil, size: CGSize(width: width, height: bounds.height)),
                             motion: still ? nil : UDMotion(translationX: .init(from: -width, to: bounds.width), duration: 1.4,
                                                            autoreverses: false, timing: .easeInEaseOut),
                             color: NSColor(UD.accentInk).cgColor)
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        needsLayout = true   // 强调色切换也走到这里，让滑块重新上色
        NSColor(UD.uw05).setFill()
        bounds.fill(using: .sourceOver)
    }
}
#endif
