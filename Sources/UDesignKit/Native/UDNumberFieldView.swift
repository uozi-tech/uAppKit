#if canImport(AppKit)
import AppKit
import SwiftUI

/// `UDSettingsNumberField` 的 AppKit 版：整数输入框，可带单位。
///
/// 输入过程中只要是范围内的数就立刻回调；越界的等按回车或离开时夹回范围，框里的字也跟着变。
/// 代码里给 `value` 赋值不触发 `onChange`。
public final class UDNumberFieldView: UDInputView {
    public var value: Int {
        didSet { if value != oldValue || line.text.isEmpty { show(value) } }
    }
    public var onChange: ((Int) -> Void)?

    private let range: ClosedRange<Int>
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
        self.onChange = onChange
        super.init(label: nil, errorMessage: nil, showsFocusRing: false)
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
        NSLayoutConstraint.activate([box.heightAnchor.constraint(equalToConstant: 28), box.widthAnchor.constraint(equalToConstant: width)])
        if let suffix { trailingView = UDLabel(suffix, style: .note, color: UDNSColor.text3, lines: 1) }
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        show(value)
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
