#if canImport(AppKit)
import AppKit
import SwiftUI

/// 单选卡片：竖排几张「圆点 + 标题 + 说明」，整张可点。选项少、每项都要解释清楚时用；只有短标签时用 `UDSegmentedView`。
/// 代码里给 `selection` 赋值不触发 `onChange`。
public final class UDRadioCardsView<Value: Hashable>: NSView {
    public typealias Option = (value: Value, title: String, detail: String)

    public var selection: Value { didSet { if selection != oldValue { sync() } } }
    public var onChange: ((Value) -> Void)?
    private let options: [Option]
    private let cards: [UDRadioCard]

    public init(selection: Value, options: [Option], onChange: ((Value) -> Void)? = nil) {
        self.selection = selection
        self.options = options
        self.onChange = onChange
        cards = options.map { UDRadioCard(title: $0.title, detail: $0.detail) }
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        let stack = UDDialogStack.group(cards, spacing: UD.Space.sm)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for (card, option) in zip(cards, options) {
            card.onPress = { [weak self] in
                guard let self, self.selection != option.value else { return }
                self.selection = option.value
                self.onChange?(option.value)
            }
        }
        sync()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private func sync() {
        for (card, option) in zip(cards, options) { card.isSelected = option.value == selection }
    }
}

final class UDRadioCard: UDNativeButton {
    var isSelected = false { didSet { if isSelected != oldValue { refresh() } } }

    private let detail: String
    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let detailFont = UDTextStyle.note.nsFont
    private static let padding: CGFloat = 8
    private static let dot: CGFloat = 13
    private static let gap: CGFloat = 2

    init(title: String, detail: String) {
        self.detail = detail
        super.init()
        self.title = title
        setAccessibilityRole(.radioButton)
        setAccessibilityHelp(detail)
        setContentHuggingPriority(.init(1), for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
    }

    override func accessibilityValue() -> Any? { isSelected ? 1 : 0 }

    private var textWidth: CGFloat { max(bounds.width - Self.padding * 3 - Self.dot, 0) }

    private func height(_ text: String, _ font: NSFont) -> CGFloat {
        guard bounds.width > 0, !text.isEmpty else { return UDPanelNativeStyle.singleLineHeight(font) }
        return UDPanelNativeStyle.wrappedTextHeight(text, font: font, width: textWidth)
    }

    override var contentSize: CGSize {
        CGSize(width: 200, height: height(title, Self.titleFont) + Self.gap + height(detail, Self.detailFont) + Self.padding * 2)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { invalidateIntrinsicContentSize() }
    }

    override var contentOpacity: CGFloat { isEnabled ? 1 : UDPlainButtonStyle.disabledOpacity }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: UD.Radius.md) }

    override func drawContent() {
        if isSelected || showsHover { UDNativeDrawing.fill(shapePath, NSColor(isSelected ? UD.rowSelected : UD.rowHover)) }
        // 没选中的卡片用细边框，不铺灰底。
        if !isSelected {
            UDNativeDrawing.stroke(UDNativeDrawing.roundedPath(bounds.insetBy(dx: 0.5, dy: 0.5), radius: UD.Radius.md - 0.5), NSColor(UD.border), width: 1)
        }
        let titleHeight = height(title, Self.titleFont)
        let firstLine = UDPanelNativeStyle.singleLineHeight(Self.titleFont)
        UDNativeDrawing.symbol(isSelected ? "largecircle.fill.circle" : "circle", size: Self.dot, weight: .regular,
                               color: NSColor(isSelected ? UD.accentInk : UD.text3),
                               center: CGPoint(x: leadingX(Self.padding, width: Self.dot) + Self.dot / 2, y: Self.padding + firstLine / 2))
        let x = leadingX(Self.padding * 2 + Self.dot, width: textWidth)
        let alignment: NSTextAlignment = isRTL ? .right : .left
        UDPanelNativeStyle.drawWrapped(title, font: Self.titleFont, color: NSColor(UD.text),
                                       rect: CGRect(x: x, y: Self.padding, width: textWidth, height: titleHeight), alignment: alignment)
        UDPanelNativeStyle.drawWrapped(detail, font: Self.detailFont, color: NSColor(UD.text3),
                                       rect: CGRect(x: x, y: Self.padding + titleHeight + Self.gap, width: textWidth,
                                                    height: height(detail, Self.detailFont)), alignment: alignment)
    }
}
#endif
