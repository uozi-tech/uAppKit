#if canImport(AppKit)
import AppKit
import SwiftUI

/// `UDTextArea` 的 AppKit 版：多行输入框。宽度由约束决定，高度随内容在 `minHeight`...`maxHeight` 之间变，
/// 再多就在框里滚。`text` / `onChange` 的约定（含输入法组字）同 `UDTextFieldView`。
public final class UDTextAreaView: UDInputView, NSTextViewDelegate {
    public var text: String {
        get { synced }
        set {
            guard newValue != synced else { return }
            synced = newValue
            editor.replaceText(newValue)
            contentChanged()
        }
    }
    public var placeholder: String {
        didSet {
            placeholderView.stringValue = placeholder
            updateAccessibilityName()
        }
    }
    public var minHeight: CGFloat { didSet { updateHeight() } }
    public var maxHeight: CGFloat { didSet { updateHeight() } }
    public var onChange: ((String) -> Void)?
    /// 框里、文字下面的一条（工具条、附加输入行），和文字共用一个外框。高度贴内容，不算进 `minHeight` / `maxHeight`；
    /// 它自己变高变矮后调 `footerChanged()`。
    public var footer: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let footer else { return updateHeight() }
            footer.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(footer)
            NSLayoutConstraint.activate([
                footer.leadingAnchor.constraint(equalTo: box.leadingAnchor), footer.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                footer.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            ])
            footerChanged()
        }
    }
    public func footerChanged() {
        updateHeight()
        box.needsLayout = true
    }

    private static let inset = CGSize(width: 9, height: 10)
    /// 文本容器自带的行首行尾留白。
    private static let linePadding: CGFloat = 5

    private let font: NSFont
    private let scroll: NSScrollView
    private let editor: UDEditorTextView
    private let placeholderView = NSTextField(wrappingLabelWithString: "")
    private var heightConstraint: NSLayoutConstraint?
    private var minimumConstraint: NSLayoutConstraint?
    /// 见 `UDLineInput.synced`。
    private var synced: String

    public init(label: String? = nil, placeholder: String = "", text: String = "", errorMessage: String? = nil,
                monospaced: Bool = false, minHeight: CGFloat = 76, maxHeight: CGFloat = 180, showsFocusRing: Bool = true,
                onChange: ((String) -> Void)? = nil) {
        self.placeholder = placeholder
        self.minHeight = minHeight
        self.maxHeight = maxHeight
        self.onChange = onChange
        synced = text
        font = monospaced ? UDNSFont.mono(13) : UDNSFont.body
        (scroll, editor) = UDEditorTextView.makeScrollable()
        super.init(label: label, errorMessage: errorMessage, showsFocusRing: showsFocusRing)

        editor.font = font
        // 空文字不用设：设一次会让系统去加载输入光标那套库，每个输入框白花几毫秒。
        if !text.isEmpty { editor.string = text }
        editor.delegate = self
        editor.onCompositionChange = { [weak self] in self?.contentChanged() }
        editor.onFocusChange = { [weak self] focused in
            if !focused { self?.syncFromEditor() }
            self?.focusChanged(focused)
        }
        placeholderView.stringValue = placeholder
        placeholderView.font = font
        placeholderView.textColor = NSColor(UD.text4)
        placeholderView.isSelectable = false
        placeholderView.setAccessibilityElement(false)
        box.addSubview(placeholderView)
        box.addSubview(scroll)
        box.layoutContent = { [weak self] in self?.layoutContent(in: $0) }
        // 弹窗放不下时先压矮它（不低于 minHeight），下面的按钮不会被顶出去。
        let ideal = box.heightAnchor.constraint(equalToConstant: minHeight)
        ideal.priority = .init(480)
        let minimum = box.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight)
        NSLayoutConstraint.activate([ideal, minimum])
        heightConstraint = ideal
        minimumConstraint = minimum
        updateAccessibilityName()
        contentChanged()
    }

    override var responder: NSView? { editor }

    override func enabledChanged() {
        editor.isEditable = isEnabled
        editor.isSelectable = isEnabled
    }

    override func updateAccessibilityName() {
        let name = label.flatMap { $0.isEmpty ? nil : $0 } ?? placeholder
        editor.setAccessibilityLabel(name.isEmpty ? nil : name)
    }

    // MARK: 布局

    private func layoutContent(in bounds: CGRect) {
        var bounds = bounds
        let footer = footerHeight
        bounds.size.height = max(bounds.height - footer, 0)
        scroll.frame = bounds.insetBy(dx: Self.inset.width, dy: Self.inset.height)
        // 标签自带 2pt 留白，往外让 2pt 才和光标对齐。
        let area = scroll.frame.insetBy(dx: Self.linePadding - 2, dy: 0)
        let height = placeholderView.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: max(area.width, 0), height: 10_000)).height ?? 0
        placeholderView.frame = CGRect(x: area.minX, y: area.minY, width: max(area.width, 0), height: min(height, area.height))
        updateHeight(footer: footer)
    }

    private func contentChanged() {
        placeholderView.isHidden = !editor.string.isEmpty
        updateHeight()
    }

    private var footerHeight: CGFloat { footer?.fittingSize.height ?? 0 }

    /// - Parameter footer: 已经量过的工具条高度；量一次要解一遍它的约束，不重复量。
    private func updateHeight(footer: CGFloat? = nil) {
        let width = box.bounds.width - (Self.inset.width + Self.linePadding) * 2
        guard width > 0 else { return }
        let extra = footer ?? footerHeight
        let content = UDTextMeasure.height(of: editor.string, font: font, width: width, cap: maxHeight) + Self.inset.height * 2
        let height = min(max(content, minHeight), max(maxHeight, minHeight)) + extra
        if heightConstraint?.constant != height { heightConstraint?.constant = height }
        if minimumConstraint?.constant != minHeight + extra { minimumConstraint?.constant = minHeight + extra }
    }

    // MARK: 输入

    private func syncFromEditor() {
        guard editor.string != synced else { return }
        synced = editor.string
        onChange?(synced)
    }

    public func textDidChange(_ notification: Notification) {
        contentChanged()
        if !editor.hasMarkedText() { syncFromEditor() }
    }

    public func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if let onCancel {
            onCancel()
            return true
        }
        return pressButton(withKey: "\u{1b}")
    }
}
#endif
