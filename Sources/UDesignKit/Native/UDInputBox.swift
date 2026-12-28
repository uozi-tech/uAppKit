#if canImport(AppKit)
import AppKit
import SwiftUI

/// 输入框的外框：底色、描边、焦点环，点留白聚焦，点外面退出编辑。
/// 里面放什么由使用方决定（`content`），`layoutContent` 负责摆。
final class UDInputBox: NSView {
    var isFocused = false { didSet { if isFocused != oldValue { focusChanged() } } }
    var isEnabled = true {
        didSet {
            alphaValue = isEnabled ? 1 : 0.55
            chrome.needsDisplay = true
        }
    }
    var hasError = false { didSet { chrome.needsDisplay = true } }
    var showsFocusRing = true { didSet { chrome.needsDisplay = true } }
    /// 点在留白上：让输入控件拿焦点。
    var onClick: (() -> Void)?
    var layoutContent: ((CGRect) -> Void)? { didSet { needsLayout = true } }

    private let chrome = UDInputChrome()
    private let outsideClicks = UDInputFocusDismissMonitor.MonitorView(frame: .zero)

    init() {
        super.init(frame: .zero)
        chrome.box = self
        addSubview(chrome)
        addSubview(outsideClicks)
        outsideClicks.onDismiss = { [weak self] in
            // 焦点还在这个框里才放开；监听里已经排除了被别的控件接管的情况。
            self?.window?.makeFirstResponder(nil)
        }
        setContentHuggingPriority(.init(1), for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func focusChanged() {
        chrome.needsDisplay = true
        outsideClicks.isFocused = isFocused
        outsideClicks.updateMonitor()
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if isEnabled { onClick?() }
    }

    override func layout() {
        super.layout()
        chrome.frame = bounds.insetBy(dx: -UDInputChrome.outset, dy: -UDInputChrome.outset)
        outsideClicks.frame = bounds
        layoutContent?(bounds)
    }
}

/// 外框的画面。焦点环压在边线上、有一半在框外，所以这层比框大一圈。
private final class UDInputChrome: NSView {
    static let outset: CGFloat = 2
    weak var box: UDInputBox?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        UDAccentRefresh.shared.add(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let box else { return }
        let rect = bounds.insetBy(dx: Self.outset, dy: Self.outset)
        let edge = UDNativeDrawing.roundedPath(rect, radius: UD.Radius.md)
        UDNativeDrawing.fill(edge, NSColor(UDInputPalette.background(enabled: box.isEnabled)))
        UDNativeDrawing.stroke(UDNativeDrawing.roundedPath(rect.insetBy(dx: 0.5, dy: 0.5), radius: UD.Radius.md - 0.5),
                               NSColor(UDInputPalette.border(focused: box.isFocused, hasError: box.hasError)), width: 1)
        UDNativeDrawing.stroke(edge, NSColor(UDInputPalette.ring(focused: box.isFocused, hasError: box.hasError,
                                                                 shown: box.showsFocusRing)), width: 3)
    }
}

/// 输入控件的公共外壳：上面一行标签、中间输入框、下面一行错误文案。
public class UDInputView: NSView {
    public var label: String? {
        didSet {
            updateCaption(labelView, label)
            updateAccessibilityName()
        }
    }
    /// 非 nil 时描边变红，并在下面显示这句话。
    public var errorMessage: String? {
        didSet {
            updateCaption(errorView, errorMessage)
            box.hasError = errorMessage != nil
        }
    }
    public var isEnabled = true {
        didSet {
            box.isEnabled = isEnabled
            enabledChanged()
        }
    }
    /// 聚焦 / 错误时外面那圈柔环。浮层里的输入框传 false：浮层自带阴影，再叠一圈像重影。
    public var showsFocusRing: Bool {
        get { box.showsFocusRing }
        set { box.showsFocusRing = newValue }
    }
    /// 是否正在编辑。
    public var isFocused: Bool { box.isFocused }
    public var onFocusChange: ((Bool) -> Void)?
    /// 按 esc。不设时交给窗口里 `keyEquivalent` 为 esc 的按钮。
    public var onCancel: (() -> Void)?

    let box = UDInputBox()
    private lazy var boxRow = NSStackView()
    private let labelView = UDInputView.makeCaption(size: 11, color: UD.text3)
    private let errorView = UDInputView.makeCaption(size: 10.5, color: UD.danger)
    private var wantsFocus = false
    /// 见 `UDKeyLoop`；没排过时 Tab 走系统默认。
    var keyLoop: UDKeyLoop.Loop?

    /// - Parameter arranges: 传 false 时不排标签和错误文案，输入框由子类自己摆。
    init(label: String?, errorMessage: String?, showsFocusRing: Bool, arranges: Bool = true) {
        self.label = label
        self.errorMessage = errorMessage
        super.init(frame: .zero)
        // 名字挂在输入控件上，标签这行字不再单独读一遍。
        labelView.setAccessibilityElement(false)
        if arranges { arrange() } else { addSubview(box) }
        box.showsFocusRing = showsFocusRing
        box.hasError = errorMessage != nil
        box.onClick = { [weak self] in self?.focus() }
        updateCaption(labelView, label)
        updateCaption(errorView, errorMessage)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private func arrange() {
        boxRow.setViews([box], in: .leading)
        boxRow.distribution = .fill
        boxRow.alignment = .centerY
        boxRow.spacing = UD.Space.sm
        let stack = NSStackView(views: [labelView, boxRow, errorView])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            boxRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    /// 排在输入框右边的按钮（「选择…」）：和框对齐，不受上面的标签、下面的错误文案影响。高度用 34 才和框等高。
    public var trailingButton: UDButtonView? {
        get { trailingView as? UDButtonView }
        set { trailingView = newValue }
    }

    var trailingView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let trailingView { boxRow.addArrangedSubview(trailingView) }
        }
    }

    // MARK: 子类实现

    /// 真正接收键盘的那个视图。
    var responder: NSView? { nil }
    func enabledChanged() {}
    func updateAccessibilityName() {}

    // MARK: 焦点

    /// 让输入框进入编辑态。还没放进窗口时先记着，进窗口后再聚焦（代替 SwiftUI 版的 `autoFocus`）。
    public func focus() {
        guard let window else {
            wantsFocus = true
            return
        }
        if !isFocused, isEnabled { window.makeFirstResponder(responder) }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, wantsFocus {
            wantsFocus = false
            focus()
        }
    }

    final func focusChanged(_ focused: Bool) {
        guard box.isFocused != focused else { return }
        box.isFocused = focused
        onFocusChange?(focused)
    }

    /// 回车 / esc 没人处理时，按下挂着同一个键的按钮（「保存」「取消」）；在弹窗里只找弹窗自己的。
    final func pressButton(withKey key: String) -> Bool {
        var root = window?.contentView
        var view = superview
        while let current = view {
            if current is UDModalView { root = current; break }
            view = current.superview
        }
        return root.map { UDKeyButton.press(key, in: $0) } ?? false
    }

    // MARK: 说明文字

    private static func makeCaption(size: CGFloat, color: Color) -> NSTextField {
        let caption = NSTextField(wrappingLabelWithString: "")
        caption.font = UDNSFont.font(size)
        caption.textColor = NSColor(color)
        caption.isSelectable = false
        caption.setContentCompressionResistancePriority(UDNativeLayout.textCompression, for: .horizontal)
        return caption
    }

    private func updateCaption(_ caption: NSTextField, _ text: String?) {
        caption.stringValue = text ?? ""
        caption.isHidden = text == nil
    }

    public override func layout() {
        super.layout()
        // 折行高度取决于宽度，宽度变了要重报。
        for caption in [labelView, errorView] where caption.preferredMaxLayoutWidth != bounds.width {
            caption.preferredMaxLayoutWidth = bounds.width
        }
    }
}

/// 找到并按下挂着某个快捷键的按钮。
///
/// 输入控件会先吃掉回车和 esc。不能靠 `window.performKeyEquivalent`：正在编辑文字时 `NSButton` 不认不带修饰键的
/// 快捷键，实测返回 false，所以自己找。
@MainActor
enum UDKeyButton {
    static func press(_ key: String, in root: NSView) -> Bool {
        func find(_ view: NSView) -> NSButton? {
            if view.isHidden { return nil }
            if let button = view as? NSButton, button.isEnabled, button.keyEquivalent == key,
               button.keyEquivalentModifierMask.isDisjoint(with: [.command, .option, .control, .shift]) { return button }
            for child in view.subviews {
                if let button = find(child) { return button }
            }
            return nil
        }
        guard let button = find(root) else { return false }
        button.performClick(nil)
        return true
    }
}

/// Tab 键顺序。
///
/// 放在 SwiftUI 里（`NSViewRepresentable`）的 AppKit 视图，窗口不会替它们排 Tab 顺序，按 Tab 会跳出去；
/// 界面建好后把要走的控件按顺序传进来，首尾自动相接。整窗都是 AppKit 时一般不用调。
///
/// 输入框自己记着前后是谁，不靠 `nextKeyView`：窗口在视图增减时会重算那条链，把排好的顺序冲掉。
@MainActor
public enum UDKeyLoop {
    /// 按钮这类平时不接收 Tab 的控件也可以列进来：只有打开「键盘导航」时才会停在上面。
    public static func connect(_ views: [NSView]) {
        let loop = Loop(views)
        for (index, view) in views.enumerated() {
            (view as? UDInputView)?.keyLoop = loop
            view.nextKeyView = views[(index + 1) % views.count]
        }
    }

    final class Loop {
        private let views: [Weak]
        private struct Weak { weak var view: NSView? }

        init(_ views: [NSView]) { self.views = views.map { Weak(view: $0) } }

        /// 从 `view` 往后（或往前）走到下一个能接收键盘的控件；转一圈都没有返回 false。
        func move(from view: UDInputView, forward: Bool) -> Bool {
            guard let start = views.firstIndex(where: { $0.view === view }) else { return false }
            for step in 1..<views.count {
                let index = (start + (forward ? step : views.count - step)) % views.count
                guard let next = views[index].view else { continue }
                let target = (next as? UDInputView)?.responder ?? next
                if target.canBecomeKeyView, view.window?.makeFirstResponder(target) == true { return true }
            }
            return false
        }
    }
}
#endif
