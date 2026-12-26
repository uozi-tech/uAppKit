#if os(macOS)
import AppKit
import SwiftUI
import UDesignKit

/// 流式文字的增量渲染：每次刷新只重新解析、替换还没定稿的末尾那段。
///
/// 回复每 50ms 刷新一次。整段重解析重排的代价随全文长度涨（`Text`：5000 字每次 45ms，2 万字 170ms），
/// 几千字以后主线程就一直被占满。以空行为界，前面的段落写完就不会再变，解析一次就够。
@MainActor
struct UDAgentIncrementalMarkdown {
    /// 从 `location`（UTF-16，已渲染文字里的位置）起到末尾，换成 `replacement`。
    struct Edit {
        let location: Int
        let replacement: NSAttributedString
    }

    private(set) var source = ""
    /// 已定稿的前缀：原文里的 UTF-8 字节数，与它渲染出来的 UTF-16 长度。
    private(set) var settledBytes = 0
    private var settledLength = 0

    /// 换成新的全文；没变返回 nil。
    mutating func update(to text: String) -> Edit? {
        guard text != source else { return nil }
        if !Self.sharesPrefix(text, source, bytes: settledBytes) {
            settledBytes = 0
            settledLength = 0
        }
        let location = settledLength
        let start = text.utf8.index(text.startIndex, offsetBy: settledBytes)
        let tail = text[start...]
        let split = tail.utf8.index(tail.startIndex, offsetBy: Self.settledPrefix(of: tail.utf8))

        let replacement = NSMutableAttributedString()
        if split > tail.startIndex {
            replacement.append(Self.render(String(tail[..<split])))
            settledBytes += text.utf8.distance(from: start, to: split)
            settledLength += replacement.length
        }
        if split < tail.endIndex { replacement.append(Self.render(String(tail[split...]))) }
        source = text
        return Edit(location: location, replacement: replacement)
    }

    /// 最后一个空行之后的位置（字节数）；没有空行为 0。
    ///
    /// 行内代码（含 ``` 围栏，缺省渲染器只认行内语法，围栏也按行内代码画）里的空行不算：从中间切开，
    /// 两头的反引号就配不上对了。
    static func settledPrefix(of bytes: Substring.UTF8View) -> Int {
        var settled = 0
        var offset = 0
        var openRun = 0        // 正开着的反引号串有几个；0 = 不在代码里
        var run = 0            // 当前连着的反引号个数
        var lineIsBlank = false // 开头那行不算空行：切在 0 没有意义
        var escaped = false
        for byte in bytes {
            if byte == UInt8(ascii: "`"), !escaped {
                run += 1
            } else {
                if run > 0 {
                    if openRun == 0 { openRun = run } else if openRun == run { openRun = 0 }
                    run = 0
                }
                escaped = byte == UInt8(ascii: "\\") && !escaped && openRun == 0
            }
            offset += 1
            switch byte {
            case UInt8(ascii: "\n"):
                if lineIsBlank, openRun == 0 { settled = offset }
                lineIsBlank = true
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"):
                break
            default:
                lineIsBlank = false
            }
        }
        return settled
    }

    private static func sharesPrefix(_ lhs: String, _ rhs: String, bytes: Int) -> Bool {
        guard bytes > 0 else { return true }
        guard lhs.utf8.count >= bytes, rhs.utf8.count >= bytes else { return false }
        return lhs.utf8.prefix(bytes).elementsEqual(rhs.utf8.prefix(bytes))
    }

    // MARK: - 样式

    private static let body = UDTextStyle.reading.nsFont
    private static let code = NSFont.monospacedSystemFont(ofSize: UDTextStyle.readingCodeSize, weight: .regular)
    /// 加上字体自身的行高正好是 `UDTextStyle.reading.line`，与 SwiftUI 侧的 `udTextStyle(.reading)` 同值。
    static let lineSpacing = UDTextStyle.reading.extraLeading
    private static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.minimumLineHeight = body.ascender.rounded() + (-body.descender).rounded(.up)
        return style
    }()

    static func render(_ markdown: String) -> NSAttributedString {
        let parsed = UDAgentPlainMessage.attributed(markdown)
        let result = NSMutableAttributedString()
        let color = NSColor(UD.text)
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var font = intent.contains(.code) ? code : body
            var traits: NSFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
            if intent.contains(.emphasized) { traits.insert(.italic) }
            if !traits.isEmpty {
                font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            result.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        return result
    }
}

/// `UDAgentPlainMessage` 的正文：铺满给它的宽度、按内容定高、可选中，自己不滚。
struct UDAgentMessageText: NSViewRepresentable {
    let text: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> UDAgentMessageTextView {
        let view = UDAgentMessageTextView.make()
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: UDAgentMessageTextView, context: Context) {
        context.coordinator.openURL = context.environment.openURL
        view.show(text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: UDAgentMessageTextView, context: Context) -> CGSize? {
        // 栈会拿 0 与无穷探伸缩性：答「多宽都行」，别真按那个宽度排一遍。没给宽度时报个够用的理想宽。
        let width = proposal.width ?? 300
        guard width.isFinite else { return CGSize(width: 10_000, height: 0) }
        guard width > 0 else { return .zero }
        return CGSize(width: width, height: nsView.height(forWidth: width))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var openURL: OpenURLAction?

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let openURL, let url = link as? URL else { return false }
            openURL(url)
            return true
        }
    }
}

final class UDAgentMessageTextView: NSTextView {
    private var markdown = UDAgentIncrementalMarkdown()
    private var measured: (width: CGFloat, height: CGFloat)?

    static func make() -> UDAgentMessageTextView {
        let view = UDAgentMessageTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
        return view
    }

    func show(_ text: String) {
        guard let edit = markdown.update(to: text), let storage = textStorage else { return }
        measured = nil
        let selection = selectedRange()
        // 重新解析过的末尾多半只在最后多了几个字：开头相同的部分不动，排版才只重做最后一段。
        let unchanged = Self.unchangedLength(of: edit, in: storage)
        let start = edit.location + unchanged
        storage.beginEditing()
        storage.replaceCharacters(
            in: NSRange(location: start, length: storage.length - start),
            with: edit.replacement.attributedSubstring(
                from: NSRange(location: unchanged, length: edit.replacement.length - unchanged)))
        storage.endEditing()
        // 选中的字没被动过就留着，边吐字边复制前文不受影响。
        if selection.length > 0, NSMaxRange(selection) <= start { setSelectedRange(selection) }
    }

    /// `edit` 的开头有多长与已显示的完全一样（文字与属性），取到段首。
    private static func unchangedLength(of edit: UDAgentIncrementalMarkdown.Edit, in storage: NSTextStorage) -> Int {
        let shown = storage.attributedSubstring(from: NSRange(location: edit.location, length: storage.length - edit.location))
        let replacement = edit.replacement.string as NSString
        let common = (replacement.commonPrefix(with: shown.string, options: .literal) as NSString).length
        let newline = replacement.range(of: "\n", options: [.backwards, .literal], range: NSRange(location: 0, length: common))
        guard newline.location != NSNotFound else { return 0 }
        let head = NSRange(location: 0, length: NSMaxRange(newline))
        return shown.attributedSubstring(from: head).isEqual(to: edit.replacement.attributedSubstring(from: head)) ? head.length : 0
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        if let measured, measured.width == width { return measured.height }
        guard let layout = textLayoutManager else { return frame.height }
        if frame.width != width { setFrameSize(NSSize(width: width, height: frame.height)) }
        layout.ensureLayout(for: layout.documentRange)
        let height = max(0, ceil(layout.usageBoundsForTextContainer.maxY))
        measured = (width, height)
        return height
    }
}
#endif
