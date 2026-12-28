#if canImport(AppKit)
import AppKit

/// 自绘按钮类控件的基类：悬停、按下、禁用、焦点环、强调色跟随，以及闭包回调。
///
/// 底子是 `NSButton`，所以快捷键（`keyEquivalent`）、空格触发、全键盘操控、VoiceOver 按下、
/// target / action 都是系统行为；子类只给尺寸、画法和焦点环形状。
/// 设了自己的 `target` / `action` 就不再走 `onPress` / `onChange`。
public class UDNativeButton: NSButton, UDSelfSizing {
    /// 按下（鼠标、快捷键、空格、VoiceOver 都算）。
    public var onPress: (() -> Void)?

    private(set) var isHovering = false
    private var hoverArea: NSTrackingArea?

    init(type: NSButton.ButtonType = .momentaryChange) {
        super.init(frame: .zero)
        setButtonType(type)
        title = ""
        isBordered = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        target = self
        action = #selector(handleAction)
        // `NSButton` 默认由 cell 对外代表自己，视图上设的角色 / 状态 VoiceOver 读不到；改由视图自己当元素。
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        setContentHuggingPriority(.defaultHigh, for: .vertical)
        UDAccentRefresh.shared.add(self)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    // MARK: - 子类实现

    /// 控件的自然尺寸。
    var contentSize: CGSize { .zero }
    /// 整体不透明度（禁用时压暗）。
    var contentOpacity: CGFloat { 1 }
    /// 进行中之类的状态：看着可用，但任何途径的按下都不触发，也没有悬停反馈。
    var blocksAction: Bool { false }
    /// 可见形状，焦点环按它画。
    var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: UD.Radius.sm) }
    func drawContent() {}
    /// 用户按下之后。
    func didPress() { onPress?() }
    /// 外观、强调色或状态变了。用图层画的部分在这里重新上色。
    func refresh() { needsDisplay = true }

    /// 带文字的控件在 `init` 里调：窗口变窄时先截断文字，而不是撑住窗口不让缩。
    final func allowTextCompression() {
        setContentCompressionResistancePriority(UDNativeLayout.textCompression, for: .horizontal)
    }

    /// 影响尺寸的属性变了。
    final func contentChanged() {
        invalidateIntrinsicContentSize()
        notifyManualParent()
        refresh()
    }

    final var showsHover: Bool { isHovering && isEnabled && !blocksAction }
    final var showsPressed: Bool { isHighlighted && isEnabled && !blocksAction }

    // MARK: - 动作

    @objc private func handleAction() { didPress() }

    // 快捷键、空格、VoiceOver 不经过命中测试，拦在发动作这一步才都拦得住。
    public override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        blocksAction ? false : super.sendAction(action, to: target)
    }

    public override func mouseDown(with event: NSEvent) {
        if !blocksAction { super.mouseDown(with: event) }
    }

    // MARK: - 状态

    public override var isEnabled: Bool { didSet { if isEnabled != oldValue { refresh() } } }
    public override var isHighlighted: Bool { didSet { refresh() } }

    private func setHovering(_ value: Bool) {
        guard isHovering != value else { return }
        isHovering = value
        refresh()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if hoverArea == nil {
            // 浮层面板不一定是 key window，里面的按钮也要有悬停。
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                      owner: self)
            addTrackingArea(area)
            hoverArea = area
        }
        // 列表滚动、布局变化把控件从指针下挪走时收不到 exited。
        if isHovering, let window, !visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
            setHovering(false)
        }
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === hoverArea { setHovering(true) }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === hoverArea { setHovering(false) }
    }

    public override func viewDidHide() {
        super.viewDidHide()
        setHovering(false)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { setHovering(false) }
        refresh()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    // MARK: - 布局与绘制

    public override var isFlipped: Bool { true }
    public override var isOpaque: Bool { false }
    public override var wantsUpdateLayer: Bool { false }
    public override var mouseDownCanMoveWindow: Bool { false }
    public override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    public override var intrinsicContentSize: NSSize { contentSize }
    public override func sizeThatFits(_ size: NSSize) -> NSSize { contentSize }
    public override func sizeToFit() { setFrameSize(contentSize) }

    public override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed { refresh() }
    }

    final var isRTL: Bool { userInterfaceLayoutDirection == .rightToLeft }

    /// 把「离起始边多远」换成实际 x，从右到左的界面自动镜像。
    final func leadingX(_ offset: CGFloat, width: CGFloat) -> CGFloat {
        isRTL ? bounds.width - offset - width : offset
    }

    public override func draw(_ dirtyRect: NSRect) {
        UDNativeDrawing.withOpacity(contentOpacity, drawContent)
    }

    public override var focusRingMaskBounds: NSRect { shapePath.boundingBox }

    public override func drawFocusRingMask() {
        UDNativeDrawing.fill(shapePath, .black)
    }

    // MARK: - 辅助功能

    public override func accessibilityChildren() -> [Any]? { [] }
    public override func isAccessibilityEnabled() -> Bool { isEnabled }

    public override func accessibilityLabel() -> String? {
        let explicit = super.accessibilityLabel()
        return explicit?.isEmpty == false ? explicit : title
    }

    public override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !blocksAction else { return false }
        performClick(nil)
        return true
    }

    /// 名字就是悬停提示那句时，VoiceOver 不再把它当帮助念第二遍（同 `udHelp`）。
    public override func accessibilityHelp() -> String? {
        let help = super.accessibilityHelp() ?? toolTip
        return help == accessibilityLabel() ? nil : help
    }
}

enum UDNativeLayout {
    /// 低于「窗口保持当前大小」（500）：默认的 750 会让一段长文字顶住整个窗口，拖不窄。
    static let textCompression = NSLayoutConstraint.Priority(490)
}

/// 切换强调色时让屏上的原生控件重绘。进程里只订阅一次，不是每个控件各挂一份。
@MainActor
final class UDAccentRefresh {
    static let shared = UDAccentRefresh()

    private let controls = NSHashTable<NSView>.weakObjects()
    private var observation: UDObservation?

    private init() {
        observation = UDObservation { [weak self] in
            _ = AccentState.shared.selected
            self?.refreshAll()
        }
    }

    func add(_ control: NSView) { controls.add(control) }

    private func refreshAll() {
        for control in controls.allObjects {
            if let button = control as? UDNativeButton { button.refresh() } else { control.needsDisplay = true }
        }
    }
}
#endif
