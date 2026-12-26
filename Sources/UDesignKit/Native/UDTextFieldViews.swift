#if canImport(AppKit)
import AppKit
import SwiftUI

/// `UDTextField` 的 AppKit 版：单行输入框，可带标签、错误文案，可做密码框。宽度由约束决定，框高 34。
///
/// - 代码里给 `text` 赋值不触发 `onChange`，只有用户输入才触发。
/// - 中文输入法组字期间不触发 `onChange`，`text` 也还是组字前的内容；选定候选词后一次给出结果。
public final class UDTextFieldView: UDInputView {
    public var text: String {
        get { line.text }
        set { line.text = newValue }
    }
    public var placeholder: String {
        didSet {
            line.placeholder = placeholder
            updateAccessibilityName()
        }
    }
    public var onChange: ((String) -> Void)? {
        get { line.onChange }
        set { line.onChange = newValue }
    }
    /// 按回车。不设时交给窗口里 `keyEquivalent` 为回车的按钮。
    public var onSubmit: (() -> Void)?

    private let line: UDLineInput
    private let revealButton: UDRevealButton?

    /// - Parameter revealable: 密码框尾部带「查看原文」眼睛钮；非密码框忽略。
    public init(label: String? = nil, placeholder: String = "", text: String = "", errorMessage: String? = nil,
                monospaced: Bool = false, isSecure: Bool = false, revealable: Bool = false, showsFocusRing: Bool = true,
                onChange: ((String) -> Void)? = nil) {
        self.placeholder = placeholder
        line = UDLineInput(text: text, font: monospaced ? UDNSFont.mono(13) : UDNSFont.body, isMasked: isSecure)
        revealButton = isSecure && revealable ? UDRevealButton() : nil
        super.init(label: label, errorMessage: errorMessage, showsFocusRing: showsFocusRing)
        line.owner = self
        line.placeholder = placeholder
        line.onChange = onChange
        line.onReturn = { [weak self] in self?.onSubmit }
        box.addSubview(line)
        box.heightAnchor.constraint(equalToConstant: 34).isActive = true
        if let revealButton {
            box.addSubview(revealButton)
            revealButton.onPress = { [weak self] in self?.toggleReveal() }
        }
        box.layoutContent = { [weak self] in self?.layoutContent(in: $0) }
        updateAccessibilityName()
    }

    override var responder: NSView? { line.field }

    override func enabledChanged() {
        line.isEnabled = isEnabled
        revealButton?.isEnabled = isEnabled
    }

    override func updateAccessibilityName() { line.accessibilityName = label ?? placeholder }

    private func toggleReveal() {
        line.isMasked.toggle()
        revealButton?.isRevealed = !line.isMasked
    }

    private func layoutContent(in bounds: CGRect) {
        let padding = UDTextField.horizontalPadding
        let trailing = revealButton == nil ? 0 : UDRevealButton.side + UD.Space.sm
        let width = max(bounds.width - padding * 2 - trailing, 0)
        let isRTL = userInterfaceLayoutDirection == .rightToLeft
        line.frame = CGRect(x: isRTL ? padding + trailing : padding, y: 0, width: width, height: bounds.height)
        let side = UDRevealButton.side
        revealButton?.frame = CGRect(x: isRTL ? padding : bounds.width - padding - side,
                                     y: (bounds.height - side) / 2, width: side, height: side)
    }
}

/// `UDSearchField` 的 AppKit 版：放大镜 + 输入 + 可选的「⌘ K」提示。宽度由约束决定，默认高 32。
/// 「⌘ K」只是提示，快捷键由使用方注册。`text` / `onChange` 的约定同 `UDTextFieldView`。
public final class UDSearchFieldView: UDInputView {
    public var text: String {
        get { line.text }
        set { line.text = newValue }
    }
    public var placeholder: String {
        didSet {
            line.placeholder = placeholder
            updateAccessibilityName()
        }
    }
    public var showsHotkeyChip: Bool {
        didSet { box.needsLayout = true }
    }
    public var onChange: ((String) -> Void)? {
        get { line.onChange }
        set { line.onChange = newValue }
    }
    public var onSubmit: (() -> Void)?

    private let line = UDLineInput(text: "", font: UDNSFont.body, isMasked: false)
    private let glass = UDSearchGlass()
    private let chip = UDHotkeyChip()

    /// - Parameter height: 放进矮工具栏时和旁边的按钮取一样高（26 / 28）。
    public init(text: String = "", placeholder: String = String(localized: "搜索", bundle: ModuleBundle.bundle),
                showsHotkeyChip: Bool = true, showsFocusRing: Bool = true, height: CGFloat = 32, onChange: ((String) -> Void)? = nil) {
        self.placeholder = placeholder
        self.showsHotkeyChip = showsHotkeyChip
        super.init(label: nil, errorMessage: nil, showsFocusRing: showsFocusRing)
        line.owner = self
        line.text = text
        line.placeholder = placeholder
        line.onChange = onChange
        line.onReturn = { [weak self] in self?.onSubmit }
        line.onFocusChange = { [weak self] in self?.glass.isActive = $0 }
        [glass, line, chip].forEach(box.addSubview)
        box.heightAnchor.constraint(equalToConstant: height).isActive = true
        box.layoutContent = { [weak self] in self?.layoutContent(in: $0) }
        updateAccessibilityName()
    }

    override var responder: NSView? { line.field }
    override func enabledChanged() { line.isEnabled = isEnabled }
    override func updateAccessibilityName() { line.accessibilityName = label ?? placeholder }

    /// 输入区窄到这个宽度以下就先收起「⌘ K」，把地方让给文字。
    private static let minimumTextWidth: CGFloat = 60

    private func layoutContent(in bounds: CGRect) {
        let padding = UD.Space.lg, spacing = UD.Space.sm
        let glassWidth = glass.size.width, chipSize = chip.size
        let available = bounds.width - padding * 2 - glassWidth - spacing
        let chipFits = showsHotkeyChip && available - chipSize.width - spacing >= Self.minimumTextWidth
        chip.isHidden = !chipFits
        let width = max(available - (chipFits ? chipSize.width + spacing : 0), 0)
        func place(_ view: NSView, leading: CGFloat, width: CGFloat, height: CGFloat) {
            let x = userInterfaceLayoutDirection == .rightToLeft ? bounds.width - leading - width : leading
            view.frame = CGRect(x: x, y: (bounds.height - height) / 2, width: width, height: height)
        }
        place(glass, leading: padding, width: glassWidth, height: glass.size.height)
        place(line, leading: padding + glassWidth + spacing, width: width, height: bounds.height)
        place(chip, leading: bounds.width - padding - chipSize.width, width: chipSize.width, height: chipSize.height)
    }
}

// MARK: - 单行输入核心

/// 框里那一行：包着真正的 `NSTextField` / `NSSecureTextField`，管文字同步、输入法、回车与 esc。
///
/// `NSTextField` 聚焦后由 field editor 接管绘制，会画到比自己宽 2–4pt 的地方；这层按输入槽裁掉，
/// 长文字滚动时不会糊到描边上。
final class UDLineInput: NSView, NSTextFieldDelegate {
    weak var owner: UDInputView?
    var onChange: ((String) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    /// 取当前的回车处理；nil 表示没设。
    var onReturn: () -> (() -> Void)? = { nil }

    private(set) var field: NSTextField
    private let font: NSFont
    /// 最后一次与外面对齐的文字。组字期间不更新，所以外面拿旧值写回来时能认出「没变」，不会打断输入法。
    private var synced: String

    var text: String {
        get { synced }
        set {
            guard newValue != synced else { return }
            synced = newValue
            let editor = field.currentEditor()
            let caretWasAtEnd = editor.map { NSMaxRange($0.selectedRange) >= ($0.string as NSString).length } ?? true
            let caret = editor?.selectedRange.location ?? 0
            field.stringValue = newValue
            if let editor = field.currentEditor() {
                let end = (editor.string as NSString).length
                editor.selectedRange = NSRange(location: caretWasAtEnd ? end : min(caret, end), length: 0)
            }
        }
    }

    var placeholder = "" { didSet { field.placeholderString = placeholder } }
    var isEnabled = true { didSet { field.isEnabled = isEnabled } }
    var alignment = NSTextAlignment.natural { didSet { field.alignment = alignment } }
    var accessibilityName = "" { didSet { field.setAccessibilityLabel(accessibilityName) } }

    /// 掩码 ⇄ 明文是两种不同的控件，切换时换一个，正在编辑的话焦点和光标位置都带过去。
    var isMasked: Bool {
        didSet {
            guard isMasked != oldValue else { return }
            let selection = field.currentEditor()?.selectedRange
            let old = field
            field = makeField()
            addSubview(field)
            needsLayout = true
            if let selection {
                window?.makeFirstResponder(field)
                field.currentEditor()?.selectedRange = selection
            }
            old.delegate = nil
            old.removeFromSuperview()
        }
    }

    init(text: String, font: NSFont, isMasked: Bool) {
        self.synced = text
        self.font = font
        self.isMasked = isMasked
        field = NSTextField()
        super.init(frame: .zero)
        clipsToBounds = true
        field = makeField()
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func makeField() -> NSTextField {
        let focusHandler: (Bool) -> Void = { [weak self] in self?.focusChanged($0) }
        let field: NSTextField
        if isMasked {
            let secure = UDSecureLineField()
            secure.onFocusChange = focusHandler
            field = secure
        } else {
            let plain = UDPlainLineField()
            plain.onFocusChange = focusHandler
            field = plain
        }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.font = font
        field.textColor = NSColor(UD.text)
        field.stringValue = synced
        field.placeholderString = placeholder
        field.isEnabled = isEnabled
        field.alignment = alignment
        field.setAccessibilityLabel(accessibilityName)
        field.delegate = self
        return field
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        // 单元格左右各自带 2pt 留白，外扩回去让文字贴齐输入槽。
        let height = ceil(field.intrinsicContentSize.height)
        field.frame = CGRect(x: -2, y: (bounds.height - height) / 2, width: bounds.width + 4, height: height)
    }

    /// 输入槽比文字高，点在上下留白时也算点到输入框。
    override func mouseDown(with event: NSEvent) { owner?.focus() }

    // MARK: 同步

    private func focusChanged(_ focused: Bool) {
        if !focused { syncFromField() }
        owner?.focusChanged(focused)
        onFocusChange?(focused)
    }

    private func syncFromField() {
        let current = field.stringValue
        guard current != synced else { return }
        synced = current
        onChange?(current)
    }

    func controlTextDidChange(_ notification: Notification) {
        // 组字中的拼音不算输入结果；选定后还会再来一次。
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        syncFromField()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if let submit = onReturn() {
                submit()
                return true
            }
            return owner?.pressButton(withKey: "\r") ?? false
        case #selector(NSResponder.cancelOperation(_:)):
            if let cancel = owner?.onCancel {
                cancel()
                return true
            }
            return owner?.pressButton(withKey: "\u{1b}") ?? false
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            guard let owner, let loop = owner.keyLoop else { return false }
            return loop.move(from: owner, forward: selector == #selector(NSResponder.insertTab(_:)))
        default:
            return false
        }
    }
}

private final class UDPlainLineField: NSTextField {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        // 按回车时 AppKit 先结束编辑再重新开始，焦点其实没走。
        if currentEditor() == nil { onFocusChange?(false) }
    }
}

private final class UDSecureLineField: NSSecureTextField {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        if currentEditor() == nil { onFocusChange?(false) }
    }
}

// MARK: - 小部件

/// 密码框尾部的「查看原文」眼睛钮。
private final class UDRevealButton: UDNativeButton {
    static let side: CGFloat = 20

    var isRevealed = false {
        didSet {
            updateName()
            refresh()
        }
    }

    init() {
        super.init()
        updateName()
    }

    private func updateName() {
        toolTip = isRevealed ? String(localized: "隐藏", bundle: ModuleBundle.bundle)
            : String(localized: "查看原文", bundle: ModuleBundle.bundle)
        setAccessibilityLabel(isRevealed ? String(localized: "隐藏原文", bundle: ModuleBundle.bundle) : toolTip)
    }

    override var contentSize: CGSize { CGSize(width: Self.side, height: Self.side) }

    override func drawContent() {
        UDNativeDrawing.symbol(isRevealed ? "eye" : "eye.slash", size: 12, weight: .regular,
                               color: NSColor(showsHover ? UD.text2 : UD.text3), center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

/// 搜索框里只看不点的小图形，点它等于点输入框。
private class UDInputDecoration: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private final class UDSearchGlass: UDInputDecoration {
    let size = UDNativeDrawing.symbolSize("magnifyingglass", size: 13, weight: .regular)
    var isActive = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        UDNativeDrawing.symbol("magnifyingglass", size: 13, weight: .regular, color: NSColor(isActive ? UD.text2 : UD.text3),
                               center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

private final class UDHotkeyChip: UDInputDecoration {
    private static let title = "⌘ K"
    private static let font = UDNSFont.mono(10.5)
    let size = CGSize(width: UDPanelNativeStyle.textWidth(title, font: font) + 12,
                      height: UDPanelNativeStyle.singleLineHeight(font) + 4)

    override func draw(_ dirtyRect: NSRect) {
        UDNativeDrawing.fill(UDNativeDrawing.roundedPath(bounds, radius: UD.Radius.xs), NSColor(UD.uw03))
        UDPanelNativeStyle.drawSingleLine(Self.title, font: Self.font, color: NSColor(UD.text4), x: 6,
                                          width: bounds.width - 12, centerY: bounds.midY)
    }
}
#endif
