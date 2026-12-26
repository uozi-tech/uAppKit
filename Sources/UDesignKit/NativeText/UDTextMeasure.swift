import CoreGraphics
#if canImport(AppKit)
import AppKit
typealias UDNativeFont = NSFont
#elseif canImport(UIKit)
import UIKit
typealias UDNativeFont = UIFont
#endif

/// 限高文本的量高：只排「够填满上限」的开头几行，与全文长度无关。
///
/// 只读长文本与输入框都有高度上限，问的其实是「内容够不够高」。SwiftUI 的 `Text` / 纵向 `TextField`
/// 每次都把全文排一遍才回答（2026-12 实测：100KB 输出挂载 250ms，输入框里有 100KB 时每键 125ms）。
@MainActor
enum UDTextMeasure {
    private static let content = NSTextContentStorage()
    private static let container: NSTextContainer = {
        let container = NSTextContainer(size: .zero)
        container.lineFragmentPadding = 0
        return container
    }()
    private static let layout: NSTextLayoutManager = {
        let layout = NSTextLayoutManager()
        layout.textContainer = container
        content.addTextLayoutManager(layout)
        return layout
    }()

    /// 一行的高度，与 SwiftUI `Text` 同值：上下两截各自取整再相加（SF Mono 11 是 14，不是 13）。
    nonisolated static func lineHeight(_ font: UDNativeFont) -> CGFloat {
        font.ascender.rounded() + (-font.descender).rounded(.up) + font.leading.rounded(.up)
    }

    /// 行高钉成 `lineHeight` 的文字属性。TextKit 自己排出来的行距比 `Text` 紧，换过来的地方会显得挤。
    static func attributes(font: UDNativeFont) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.alignment = .left
        style.minimumLineHeight = lineHeight(font)
        return [.font: font, .paragraphStyle: style]
    }

    /// `text` 在 `width` 宽度下的高度，封顶 `cap`。
    static func height(of text: String, font: UDNativeFont, width: CGFloat, cap: CGFloat) -> CGFloat {
        let line = lineHeight(font)
        guard cap > line else { return cap }
        guard !text.isEmpty else { return line }
        let width = max(width, 1)
        let lines = Int((cap / line).rounded(.up)) + 1
        // 每个 UTF-16 单元按至少 1pt 宽估：再窄的字也填得满 `lines` 行。
        let head = head(of: text, maxLines: lines, maxUnits: lines * Int(min(width, 10_000).rounded(.up)))
        guard !head.isTruncated else { return cap }

        layout.textContainer?.size = CGSize(width: width, height: 0)
        content.attributedString = NSAttributedString(string: head.text, attributes: attributes(font: font))
        defer { content.attributedString = nil }
        var height: CGFloat = 0
        layout.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
            height = fragment.layoutFragmentFrame.maxY
            return height < cap
        }
        return min(max(ceil(height), line), cap)
    }

    /// 开头最多 `maxLines` 行、`maxUnits` 个 UTF-16 单元；后面还有没有。只走到界限为止，不数全文。
    nonisolated static func head(of text: String, maxLines: Int, maxUnits: Int) -> (text: String, isTruncated: Bool) {
        let scalars = text.unicodeScalars
        var lines = 0
        var units = 0
        var index = scalars.startIndex
        while index < scalars.endIndex {
            guard lines < maxLines, units < maxUnits else { return (String(scalars[..<index]), true) }
            let scalar = scalars[index]
            if scalar == "\n" { lines += 1 }
            units += UTF16.width(scalar)
            index = scalars.index(after: index)
        }
        return (text, false)
    }
}

extension String {
    /// 只显示一行的长文本交给 `Text(...).lineLimit(1)` 之前截个头：尾巴反正画不出来，但 `Text` 会先把
    /// 整串量一遍（1MB 参数的收起行挂载 45ms、排队条带 71ms）。
    var udSingleLineHead: String {
        UDTextMeasure.head(of: self, maxLines: 2, maxUnits: 1_000).text
    }
}
