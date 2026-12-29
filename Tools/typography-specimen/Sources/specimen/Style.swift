import AppKit
import SwiftUI
import UDesignKit

/// 提案里的文字样式：字号、字重、行高绑在一起。不带 kern——系统字体已按字号自带字距，再加会连汉字一起挤。
struct Style {
    var size: CGFloat
    var line: CGFloat
    var weight: Font.Weight = .regular
    var mono = false

    static let page = Style(size: 20, line: 26, weight: .semibold)
    static let section = Style(size: 15, line: 20, weight: .semibold)
    static let reading = Style(size: 14, line: 22)
    static let body = Style(size: 13, line: 18)
    static let strong = Style(size: 13, line: 18, weight: .semibold)
    static let note = Style(size: 12, line: 17)
    static let label = Style(size: 11, line: 15)
    static let code = Style(size: 12, line: 18, mono: true)
    static let metric = Style(size: 11, line: 15, mono: true)

    /// `Text` 不加行距时的行高，算法同 `UDTextMeasure.lineHeight`。
    var naturalLine: CGFloat {
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size)
        return font.ascender.rounded() + (-font.descender).rounded(.up) + font.leading.rounded(.up)
    }

    var font: Font { mono ? UD.mono(size, weight: weight) : UD.font(size, weight: weight) }
}

extension View {
    /// 多出来的行高上下平分。不用 `.lineHeight(.exact)`：它把空隙全放在字下面（TextKit 的 min/maxLineHeight 则全放在上面），
    /// 单行文字在气泡、按钮里会偏离中线。
    func style(_ s: Style, _ color: Color = UD.text) -> some View {
        let extra = s.line - s.naturalLine
        return font(s.font).foregroundStyle(color).lineSpacing(extra).padding(.vertical, extra / 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    func old(_ size: CGFloat, _ weight: Font.Weight = .regular, _ color: Color = UD.text, mono: Bool = false, spacing: CGFloat = 0) -> some View {
        font(mono ? UD.mono(size, weight: weight) : UD.font(size, weight: weight)).foregroundStyle(color).lineSpacing(spacing)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 行内代码。
func rich(_ parts: [(String, Bool)], code: CGFloat) -> AttributedString {
    parts.reduce(into: AttributedString()) { out, part in
        var s = AttributedString(part.0)
        if part.1 { s.font = UD.mono(code); s.backgroundColor = UD.uw06 }
        out += s
    }
}
