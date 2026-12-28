import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// 文字样式：字号、行高、字重绑在一起，SwiftUI 与 AppKit 取同一份数值。来由与用法见 `docs/typography.md`。
///
/// 六档字号（11 / 12 / 13 / 14 / 15 / 20），不设半档。行高按中文定：汉字没有升部降部，字面比英文满，
/// 同样的行高看着更挤。这里不带字距——系统字体已按字号自带，再收会连汉字一起挤。
public struct UDTextStyle: Sendable, Equatable {
    public enum Weight: Sendable { case regular, medium, semibold }

    public let size: CGFloat
    /// 一行占的高度，也是折行后的行距。
    public let line: CGFloat
    public let weight: Weight
    public let isMonospaced: Bool

    public init(size: CGFloat, line: CGFloat, weight: Weight = .regular, isMonospaced: Bool = false) {
        self.size = size
        self.line = line
        self.weight = weight
        self.isMonospaced = isMonospaced
    }

    /// 页标题。
    public static let page = UDTextStyle(size: 20, line: 26, weight: .semibold)
    /// 小节标题。
    public static let section = UDTextStyle(size: 15, line: 20, weight: .semibold)
    /// 长文：AI 回答、PR 正文。
    public static let reading = UDTextStyle(size: 14, line: 22)
    /// 界面正文、行标题。
    public static let body = UDTextStyle(size: 13, line: 18)
    /// 与正文同字号的强调：分组标题。
    public static let emphasis = UDTextStyle(size: 13, line: 18, weight: .semibold)
    /// 说明文字。
    public static let note = UDTextStyle(size: 12, line: 17)
    /// 标签、列头、时间。中文不要比这一档更小。
    public static let label = UDTextStyle(size: 11, line: 15)
    /// 代码、路径。
    public static let code = UDTextStyle(size: 12, line: 18, isMonospaced: true)
    /// 数值、工具调用。
    public static let metric = UDTextStyle(size: 11, line: 15, isMonospaced: true)

    /// 长文一行最多 40 个汉字。
    public static let readingMaxWidth: CGFloat = 40 * reading.size
    /// 长文里的行内代码比正文小一号：等宽字更宽，同字号显得偏大。
    public static let readingCodeSize: CGFloat = reading.size - 1

    /// `line` 比字体自身行高多出来的部分。
    public var extraLeading: CGFloat { max(0, line - UDTextMeasure.lineHeight(nativeFont)) }

    public var font: Font {
        .system(size: size, weight: weight.font, design: isMonospaced ? .monospaced : .default)
    }

    var nativeFont: UDNativeFont {
        #if canImport(AppKit)
        return isMonospaced ? UDNSFont.mono(size, weight: weight.native) : UDNSFont.font(size, weight: weight.native)
        #else
        return isMonospaced ? .monospacedSystemFont(ofSize: size, weight: weight.native) : .systemFont(ofSize: size, weight: weight.native)
        #endif
    }
}

private extension UDTextStyle.Weight {
    var font: Font.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }

    var native: UDNativeFont.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }
}

public extension View {
    /// 套用文字样式。多出来的行高上下平分：`.lineHeight(.exact)` 会把空隙全放在字的下面，
    /// 单行文字在按钮、气泡里会偏离中线。取整到 pt，1 倍屏上不发虚。
    func udTextStyle(_ style: UDTextStyle) -> some View {
        let extra = style.extraLeading
        let top = (extra / 2).rounded(.down)
        return font(style.font)
            .lineSpacing(extra)
            .padding(.top, top)
            .padding(.bottom, extra - top)
    }
}

#if canImport(AppKit)
public extension UDTextStyle {
    var nsFont: NSFont { nativeFont }

    /// `NSTextField` / `NSTextView` 的文字属性。TextKit 固定行高时把空隙全放在字的上面，用基线偏移挪回中间。
    func attributes(color: NSColor, alignment: NSTextAlignment = .natural) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        paragraph.alignment = alignment
        // 避免「128 GB」的单位单独掉到下一行。
        paragraph.lineBreakStrategy = .standard
        return [.font: nsFont, .foregroundColor: color, .paragraphStyle: paragraph.copy(),
                .baselineOffset: extraLeading - (extraLeading / 2).rounded(.down)]
    }
}
#endif
