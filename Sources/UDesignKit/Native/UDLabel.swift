#if canImport(AppKit)
import AppKit
import SwiftUI

/// 静态文字：字号行高取自 `UDTextStyle`，默认折行。
///
/// 抗压低于窗口大小，长文字不会顶住窗口；和按钮排在同一行时传 `yieldsWidth: true`，
/// 有空位就占满、不够时先缩它，不会把按钮挤没。
public final class UDLabel: NSTextField, UDSelfSizing {
    public var text: String { didSet { if text != oldValue { apply() } } }
    public var style: UDTextStyle { didSet { if style != oldValue { apply() } } }
    public var color: NSColor { didSet { if color != oldValue { apply() } } }

    /// - Parameters:
    ///   - lines: 最多几行，0 不限；一行时用 `truncation` 决定从哪头截。
    public init(_ text: String = "", style: UDTextStyle = .body, color: NSColor = UDNSColor.text, lines: Int = 0,
                truncation: NSLineBreakMode = .byTruncatingTail, yieldsWidth: Bool = false) {
        self.text = text
        self.style = style
        self.color = color
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        maximumNumberOfLines = lines
        lineBreakMode = lines == 1 ? truncation : .byWordWrapping
        cell?.wraps = lines != 1
        cell?.truncatesLastVisibleLine = lines > 1
        setContentCompressionResistancePriority(yieldsWidth ? .defaultLow : UDNativeLayout.textCompression, for: .horizontal)
        if yieldsWidth { setContentHuggingPriority(.init(1), for: .horizontal) }
        apply()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override var alignment: NSTextAlignment { didSet { if alignment != oldValue { apply() } } }

    private func apply() {
        var attributes = style.attributes(color: color)
        if let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
            paragraph.lineBreakMode = lineBreakMode
            paragraph.alignment = alignment
            attributes[.paragraphStyle] = paragraph
        }
        attributedStringValue = NSAttributedString(string: text, attributes: attributes)
        natural = nil
        wrapped = nil
        notifyManualParent()
    }

    // MARK: 直接摆位置时用

    private var natural: NSSize?
    private var wrapped: (width: CGFloat, height: CGFloat)?

    /// `frame` 比看得见的文字左右多出来的部分。
    private var sideInsets: CGFloat { alignmentRectInsets.left + alignmentRectInsets.right }

    /// 不折行时的大小。
    var naturalSize: NSSize {
        if let natural { return natural }
        let size = cell?.cellSize ?? .zero
        let rounded = NSSize(width: ceil(size.width - sideInsets), height: ceil(size.height))
        natural = rounded
        return rounded
    }

    func height(for width: CGFloat) -> CGFloat {
        guard maximumNumberOfLines != 1, width > 0, width < naturalSize.width else { return naturalSize.height }
        if let wrapped, wrapped.width == width { return wrapped.height }
        let height = ceil(cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width + sideInsets, height: .greatestFiniteMagnitude)).height ?? 0)
        wrapped = (width, height)
        return height
    }
}

/// 静态 SF 符号，按墨迹居中，尺寸同 `Image(systemName:)`。只是装饰，读屏不念。
public final class UDSymbolView: NSView, UDSelfSizing {
    private let name: String
    private let size: CGFloat
    private let weight: NSFont.Weight
    /// nil 用当前强调色并跟随切换。
    public var color: NSColor? { didSet { needsDisplay = true } }

    public init(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor? = nil) {
        self.name = name
        self.size = size
        self.weight = weight
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            setContentHuggingPriority(.required, for: axis)
            setContentCompressionResistancePriority(.required, for: axis)
        }
        UDAccentRefresh.shared.add(self)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override var isFlipped: Bool { true }

    public override var intrinsicContentSize: NSSize {
        let frame = UDNativeDrawing.symbolSize(name, size: size, weight: USymbolMetrics.fontWeight(weight))
        return NSSize(width: ceil(frame.width), height: ceil(frame.height))
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        UDNativeDrawing.symbol(name, size: size, weight: USymbolMetrics.fontWeight(weight), color: color ?? NSColor(UD.accentInk),
                               center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}
#endif
