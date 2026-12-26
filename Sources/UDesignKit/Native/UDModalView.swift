#if canImport(AppKit)
import AppKit
import SwiftUI

/// `UDModal` 的 AppKit 版：铺满父视图的背板 + 居中卡片。
///
/// 自适应：卡片宽度取 `width`，窗口放不下时跟着变窄；内容比窗口高时卡片封顶、内容在里面滚。
/// 点卡片外面、按 ESC 都调 `onDismiss`（ESC 规则见 `UDModalEscape`），要不要关由使用方决定。
/// 卡片内容用约束撑开高度，不要自己定宽；一般用 `UDDialogStack` 拼。
///
/// 弹出时接管键盘（内容里没有输入框要焦点时由弹窗自己拿），回车按下挂着回车的按钮，底下的列表收不到按键；
/// 关掉后焦点还给原来的控件。
public final class UDModalView: NSView {
    public var onDismiss: () -> Void

    private let card: UDModalCardView
    private var escape: UDModalEscape.Registration?
    /// 刚弹出时忽略背板点击：双击触发按钮的第二下会落在背板上，把弹窗立刻关掉。
    private var armedAt = Date.distantFuture
    private var pressedBackdrop = false
    private weak var previousResponder: NSResponder?

    public init(content: NSView, width: CGFloat, cornerRadius: CGFloat = UD.ModalCard.cornerRadius, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        card = UDModalCardView(content: content, cornerRadius: cornerRadius)
        super.init(frame: .zero)
        wantsLayer = true
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        // 都低于「窗口保持当前大小」（500），弹窗不会撑住窗口；又高于文字的抗压（490），长文字只能折行，撑不宽卡片。
        let ideal = card.widthAnchor.constraint(equalToConstant: width)
        ideal.priority = .init(494)
        let inset = UD.ModalCard.windowInset * 2
        let fitsWidth = card.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -inset)
        let fitsHeight = card.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, constant: -inset)
        for constraint in [fitsWidth, fitsHeight] { constraint.priority = .init(495) }
        NSLayoutConstraint.activate([
            ideal, fitsWidth, fitsHeight,
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        let registration = UDModalEscape.Registration(view: self) { [weak self] in self?.onDismiss() }
        escape = registration
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let escape else { return }
        if window == nil {
            UDModalEscape.unregister(escape)
        } else {
            UDModalEscape.register(escape)
            armedAt = Date(timeIntervalSinceNow: NSEvent.doubleClickInterval + 0.05)
            takeKeyboard()
        }
    }

    // MARK: 键盘

    public override var acceptsFirstResponder: Bool { true }
    public override var focusRingType: NSFocusRingType { get { .none } set {} }

    private func takeKeyboard() {
        guard let window else { return }
        previousResponder = Self.owner(of: window.firstResponder)
        // 内容里的输入框可能同一轮里就要焦点，等它们先拿。
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, !self.contains(Self.owner(of: window.firstResponder)) else { return }
            window.makeFirstResponder(self)
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, let window, contains(Self.owner(of: window.firstResponder)) else { return }
        let previous = previousResponder as? NSView
        window.makeFirstResponder(previous?.window === window ? previous : nil)
    }

    /// 字段编辑器归还给它正在编辑的输入框。
    private static func owner(of responder: NSResponder?) -> NSResponder? {
        guard let editor = responder as? NSTextView, editor.isFieldEditor else { return responder }
        return editor.delegate as? NSView ?? editor
    }

    private func contains(_ responder: NSResponder?) -> Bool {
        (responder as? NSView)?.isDescendant(of: self) ?? false
    }

    public override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .carriageReturn, .enter: _ = UDKeyButton.press("\r", in: self)
        case .tab: window?.selectKeyView(following: self)
        default: break   // 吞掉，别漏给底下的列表
        }
    }

    // MARK: 背板

    public override var mouseDownCanMoveWindow: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    /// 弹窗底下的界面不能再点到、滚到。
    public override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit == nil && frame.contains(point) ? self : hit
    }

    public override func mouseDown(with event: NSEvent) { pressedBackdrop = true }

    public override func mouseUp(with event: NSEvent) {
        defer { pressedBackdrop = false }
        let point = convert(event.locationInWindow, from: nil)
        if pressedBackdrop, Date() >= armedAt, bounds.contains(point), !card.frame.contains(point) { onDismiss() }
    }

    public override func rightMouseDown(with event: NSEvent) {}
    public override func scrollWheel(with event: NSEvent) {}

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        // 日间透明（靠卡片阴影浮起），夜间压暗 35%。
        guard effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else { return }
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill(using: .sourceOver)
    }
}

/// 弹窗卡片：底色、圆角、两层投影，内容放在滚动区里。
private final class UDModalCardView: NSView {
    private let cornerRadius: CGFloat
    private let contact = CALayer()
    private let ambient = CALayer()
    private let surface = NSView()

    init(content: NSView, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        for (shadow, radius) in [(ambient, 18.0), (contact, 1.0)] {
            shadow.shadowRadius = radius
            shadow.shadowOffset = .zero
            shadow.shadowOpacity = 1
            layer?.addSublayer(shadow)
        }
        surface.wantsLayer = true
        surface.layer?.cornerRadius = cornerRadius
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true

        let scroll = UDModalScrollView()
        scroll.documentView = content
        for view in [surface, scroll, content] { view.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(surface)
        surface.addSubview(scroll)
        // 高度跟内容走，但让位于「不超过窗口」。
        let hugsContent = scroll.heightAnchor.constraint(equalTo: content.heightAnchor)
        hugsContent.priority = UDNativeLayout.textCompression
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor), surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor), surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: surface.topAnchor), scroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            hugsContent,
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityModal(true)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    /// 点在卡片空白处：不触发关闭，也不让事件漏到背板。
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shadow in [contact, ambient] {
            shadow.frame = bounds
            shadow.shadowPath = UDNativeDrawing.roundedPath(bounds, radius: cornerRadius)
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surface.layer?.backgroundColor = NSColor(UD.overlay).cgColor
            contact.shadowColor = NSColor(UD.ModalCard.contactShadow).cgColor
            ambient.shadowColor = NSColor(UD.ModalCard.ambientShadow).cgColor
            CATransaction.commit()
        }
    }
}

/// 内容放得下时不显示滚动条、不回弹；从顶端排起。
private final class UDModalScrollView: NSScrollView {
    private final class TopClipView: NSClipView {
        override var isFlipped: Bool { true }
    }

    init() {
        super.init(frame: .zero)
        contentView = TopClipView()
        drawsBackground = false
        contentView.drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        verticalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
}

public extension UDModalView {
    /// `UDConfirmModal` 的 AppKit 版：危险操作的确认弹窗，右下「取消 / 删除」。
    ///
    /// 没有挂回车：危险操作不该被误按触发。
    static func confirm(title: String, message: String,
                        confirmTitle: String = String(localized: "删除", bundle: ModuleBundle.bundle),
                        cancelTitle: String = String(localized: "取消", bundle: ModuleBundle.bundle),
                        width: CGFloat = 380, onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void) -> UDModalView {
        let text = UDDialogStack.group([
            UDLabel(title, style: UDDialogStack.titleStyle),
            UDLabel(message, style: .note, color: UDNSColor.text2),
        ], spacing: 4)
        let header = UDDialogStack.row([UDWarningBadge(), text], spacing: UD.Space.lg)
        header.alignment = .top
        let content = UDDialogStack(rows: [header], footer: UDDialogStack.footer(buttons: [
            UDButtonView(cancelTitle, style: .secondary, onPress: onCancel),
            UDButtonView(confirmTitle, style: .danger, onPress: onConfirm),
        ]))
        content.spacing = UD.Space.xl
        return UDModalView(content: content, width: width, onDismiss: onCancel)
    }
}

/// 确认弹窗左上的红色警示图标。
private final class UDWarningBadge: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: 36, height: 36) }
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        UDNativeDrawing.fill(UDNativeDrawing.roundedPath(bounds, radius: 10), NSColor(UD.danger.opacity(0.14)))
        UDNativeDrawing.stroke(UDNativeDrawing.roundedPath(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 9.5),
                               NSColor(UD.danger.opacity(0.3)), width: 1)
        UDNativeDrawing.symbol("exclamationmark.triangle", size: 16, weight: .medium, color: NSColor(UD.danger),
                               center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}
#endif
