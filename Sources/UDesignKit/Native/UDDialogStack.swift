#if canImport(AppKit)
import AppKit

/// 弹窗内容的标准排法：标题、若干行、右下一排按钮。边距与间距同 SwiftUI 版的弹窗。
///
/// ```swift
/// let content = UDDialogStack(title: "重命名仓库", rows: [hint, field],
///                             footer: UDDialogStack.footer(message: problem, buttons: [cancel, save]))
/// UDModalView(content: content, width: 400) { … }
/// ```
///
/// 每行都和内容等宽；`isHidden = true` 的行不占位。
public final class UDDialogStack: NSStackView {
    public static let insets = NSEdgeInsets(top: 20, left: 22, bottom: 16, right: 22)
    public static let titleStyle = UDTextStyle(size: 14, line: 20, weight: .medium)

    public init(title: String? = nil, rows: [NSView], footer: NSView? = nil) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        distribution = .fill
        spacing = UD.Space.lg
        edgeInsets = Self.insets
        if let title { addRow(UDLabel(title, style: Self.titleStyle)) }
        rows.forEach(addRow)
        if let footer { addRow(footer) }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public func addRow(_ row: NSView) {
        addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: widthAnchor, constant: -(Self.insets.left + Self.insets.right)).isActive = true
    }

    /// 按钮行：`message` 占左边的空位（放校验提示），不够宽时先缩它。
    public static func footer(message: NSView? = nil, buttons: [NSView]) -> NSStackView {
        row([message ?? spacer()] + buttons, spacing: UD.Space.sm)
    }

    /// 横排一行，垂直居中，剩余宽度给抱紧优先级最低的那个。
    public static func row(_ views: [NSView], spacing: CGFloat = UD.Space.md) -> NSStackView {
        let row = NSStackView(views: views)
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = spacing
        return row
    }

    /// 竖排一组，每个都等宽；用于「小标题 + 内容」。
    public static func group(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
        let group = NSStackView(views: views)
        group.orientation = .vertical
        group.alignment = .leading
        group.distribution = .fill
        group.spacing = spacing
        for view in views { view.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true }
        return group
    }

    /// 占住剩余宽度的空白。
    public static func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return view
    }
}
#endif
