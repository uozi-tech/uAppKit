#if canImport(AppKit)
import AppKit
import SwiftUI

/// `UDSettingsNumberField` 的 AppKit 版：整数输入框，可带单位。
///
/// 输入过程中只要是范围内的数就立刻回调；越界的等按回车或离开时夹回范围，框里的字也跟着变。
/// 代码里给 `value` 赋值不触发 `onChange`。
public final class UDNumberFieldView: UDInputView, UDSelfSizing {
    public var value: Int {
        didSet { if value != oldValue || line.text.isEmpty { show(value) } }
    }
    public var onChange: ((Int) -> Void)?

    private let range: ClosedRange<Int>
    private let boxWidth: CGFloat
    private let suffixView: UDLabel?
    private let line = UDLineInput(text: "", font: UDNSFont.mono(13), isMasked: false)
    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    public init(value: Int, in range: ClosedRange<Int>, width: CGFloat = 80, suffix: String? = nil, accessibilityName: String? = nil,
                onChange: ((Int) -> Void)? = nil) {
        self.value = value
        self.range = range
        boxWidth = width
        suffixView = suffix.map { UDLabel($0, style: .note, color: UDNSColor.text3, lines: 1) }
        self.onChange = onChange
        super.init(label: nil, errorMessage: nil, showsFocusRing: false, arranges: false)
        line.owner = self
        line.alignment = .right
        line.accessibilityName = accessibilityName ?? ""
        line.onChange = { [weak self] _ in self?.typed() }
        line.onFocusChange = { [weak self] focused in if !focused { self?.commit() } }
        line.onReturn = { [weak self] in { self?.commit() } }
        box.addSubview(line)
        box.layoutContent = { [weak self] bounds in
            self?.line.frame = CGRect(x: 10, y: 0, width: max(bounds.width - 20, 0), height: bounds.height)
        }
        if let suffixView { addSubview(suffixView) }
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] { setContentHuggingPriority(.defaultHigh, for: axis) }
        show(value)
    }

    // 只有一个定宽的框和单位，自己摆：设置页里一行一个，不值得为它建一套约束。
    public override var isFlipped: Bool { true }
    public override var intrinsicContentSize: NSSize {
        NSSize(width: boxWidth + (suffixView.map { UD.Space.sm + $0.naturalSize.width } ?? 0), height: 28)
    }

    public override func layout() {
        super.layout()
        let y = (bounds.height - 28) / 2
        box.place(NSRect(x: isRightToLeft ? bounds.width - boxWidth : 0, y: y, width: boxWidth, height: 28))
        guard let suffixView else { return }
        let size = suffixView.naturalSize, x = boxWidth + UD.Space.sm
        suffixView.place(NSRect(x: isRightToLeft ? bounds.width - x - size.width : x, y: ((bounds.height - size.height) / 2 - 0.01).rounded(), width: size.width, height: size.height))
    }

    public override func setAccessibilityLabel(_ label: String?) { line.accessibilityName = label ?? "" }
    public override func accessibilityLabel() -> String? { line.accessibilityName }

    override var responder: NSView? { line.field }
    override func enabledChanged() { line.isEnabled = isEnabled }

    private func show(_ number: Int) { line.text = Self.formatter.string(from: number as NSNumber) ?? String(number) }

    private var typedNumber: Int? { Self.formatter.number(from: line.text.trimmingCharacters(in: .whitespaces))?.intValue }

    private func typed() {
        guard let number = typedNumber, range.contains(number) else { return }
        report(number, rewritesText: false)
    }

    private func commit() {
        let number = typedNumber.map { min(max($0, range.lowerBound), range.upperBound) } ?? value
        report(number, rewritesText: true)
    }

    private func report(_ number: Int, rewritesText: Bool) {
        let changed = number != value
        let text = line.text
        value = number
        if rewritesText { show(number) } else { line.text = text }
        if changed { onChange?(number) }
    }
}
#endif
