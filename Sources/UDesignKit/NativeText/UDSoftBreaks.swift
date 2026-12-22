import Foundation

/// 给超长段落垫软换行：TextKit 排版以段落为单位，一段几十万字时「只排视口」就失效了。
///
/// 垫进去的换行带 `attribute` 标记，取回原文时按标记剔掉。只动超过 `maxParagraph` 的段落，平常的文本原样返回。
enum UDSoftBreaks {
    static let attribute = NSAttributedString.Key("UDSoftBreak")
    /// 一段最多多少个 UTF-16 单元。等宽 11pt 下约六十行；每隔这么多行有一行提前折返。
    static let maxParagraph = 4_000

    static func display(_ text: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        guard hasLongParagraph(text) else { return NSAttributedString(string: text, attributes: attributes) }
        let source = text as NSString
        let output = NSMutableString(capacity: source.length + source.length / maxParagraph + 1)
        var breaks: [Int] = []
        var position = 0
        while position < source.length {
            let window = NSRange(location: position, length: min(maxParagraph, source.length - position))
            let newline = source.range(of: "\n", options: [.backwards, .literal], range: window)
            let end: Int
            if newline.location != NSNotFound {
                end = NSMaxRange(newline)
            } else if NSMaxRange(window) == source.length || source.character(at: NSMaxRange(window)) == 0x0A {
                end = NSMaxRange(window)
            } else {
                // 别从表情或组合字符中间切开；整个窗口就是一个字符时照切，保证往前走。
                let boundary = source.rangeOfComposedCharacterSequence(at: NSMaxRange(window)).location
                end = boundary > position ? boundary : NSMaxRange(window)
            }
            output.append(source.substring(with: NSRange(location: position, length: end - position)))
            position = end
            if newline.location == NSNotFound, position < source.length, source.character(at: position) != 0x0A {
                breaks.append(output.length)
                output.append("\n")
            }
        }
        let result = NSMutableAttributedString(string: output as String, attributes: attributes)
        for location in breaks {
            result.addAttribute(attribute, value: true, range: NSRange(location: location, length: 1))
        }
        return result
    }

    static func original(_ displayed: NSAttributedString) -> String {
        let result = NSMutableAttributedString(attributedString: displayed)
        displayed.enumerateAttribute(attribute, in: NSRange(location: 0, length: displayed.length),
                                     options: [.reverse]) { value, range, _ in
            if value != nil { result.deleteCharacters(in: range) }
        }
        return result.string
    }

    /// 按 UTF-8 字节估：字节数不少于 UTF-16 单元数，只会多判、不会漏判。
    private static func hasLongParagraph(_ text: String) -> Bool {
        var run = 0
        for byte in text.utf8 {
            run = byte == 0x0A ? 0 : run + 1
            if run > maxParagraph { return true }
        }
        return false
    }
}
