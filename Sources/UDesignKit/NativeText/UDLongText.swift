import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// 只读、可选中的等宽长文本（命令输出、SQL、工具参数）：矮于 `maxHeight` 时贴内容高，超过就限高内滚。
///
/// 不用 `ScrollView { Text(...).textSelection(.enabled) }`：`Text` 要把全文排完才能首帧，100KB 约 250ms、
/// 1MB 约 2 秒，全在主线程。这里是 macOS 的 `NSTextView` / iOS 的 `UITextView`（TextKit 2），只排视口里那几行，
/// 高度也只量到上限为止（见 `UDTextMeasure`），挂载代价与长度基本无关。
///
/// TextKit 以段落为最小排版单位，所以一整行的压缩 JSON 例外：1MB 单行首帧 1.4 秒、每滚一步 400ms。
/// 这种超长段落显示时垫上软换行（见 `UDSoftBreaks`），复制时再剔掉。
///
/// 内容是命令 / JSON / 终端输出，所以恒左起，不随从右到左的界面语言翻转。
struct UDLongText: View {
    let text: String
    var fontSize: CGFloat = 11
    var color: Color = UD.text2
    /// 文字四周的留白，随内容一起滚。
    var inset: CGFloat = 0
    let maxHeight: CGFloat

    var body: some View {
        UDLongTextRepresentable(text: text, fontSize: fontSize, color: color, inset: inset, maxHeight: maxHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct UDLongTextRepresentable {
    let text: String
    let fontSize: CGFloat
    let color: Color
    let inset: CGFloat
    let maxHeight: CGFloat

    @MainActor
    private var font: UDNativeFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }

    @MainActor
    private func size(for proposal: ProposedViewSize) -> CGSize {
        // 宽度没定时给个够用的理想宽；外层 `frame(maxWidth: .infinity)` 会再按实际宽度问一次。
        let width = min(max(proposal.width ?? 300, 0), 10_000)
        let height = UDTextMeasure.height(
            of: text, font: font, width: width - inset * 2, cap: maxHeight - inset * 2)
        return CGSize(width: width, height: height + inset * 2)
    }
}

#if os(macOS)
extension UDLongTextRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> UDLongTextScrollView { UDLongTextScrollView() }

    func updateNSView(_ nsView: UDLongTextScrollView, context: Context) {
        nsView.apply(text: text, font: font, color: color, inset: inset)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: UDLongTextScrollView, context: Context) -> CGSize? {
        size(for: proposal)
    }
}

final class UDLongTextScrollView: NSScrollView {
    let textView = UDLongTextView(usingTextLayoutManager: true)
    /// 已放进去的内容。跟它比（同一份存储时 O(1)），不跟 `textView.string` 比：那是桥接串，每次更新都要逐字走。
    private var applied: (text: String, font: NSFont, color: Color)?

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        documentView = textView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func apply(text: String, font: NSFont, color: Color, inset: CGFloat) {
        let containerInset = NSSize(width: inset, height: inset)
        if textView.textContainerInset != containerInset { textView.textContainerInset = containerInset }
        if let applied, applied.text == text, applied.font == font, applied.color == color { return }
        applied = (text, font, color)
        var attributes = UDTextMeasure.attributes(font: font)
        attributes[.foregroundColor] = NSColor(color)
        textView.textStorage?.setAttributedString(UDSoftBreaks.display(text, attributes: attributes))
    }

    /// 内容放得下时没有可滚的，把滚轮交给外层：不然指针停在一张短卡片上，整条消息流就滚不动了。
    override func scrollWheel(with event: NSEvent) {
        if textView.frame.height <= contentView.bounds.height + 1 {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// 复制、拖出、交给服务菜单的都是原文，不带垫进去的软换行。
final class UDLongTextView: NSTextView {
    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let storage = textStorage else { return super.writeSelection(to: pasteboard, type: type) }
        let text = selectedRanges.map { UDSoftBreaks.original(storage.attributedSubstring(from: $0.rangeValue)) }
            .joined(separator: "\n")
        return pasteboard.setString(text, forType: .string)
    }
}
#elseif canImport(UIKit)
/// 复制出去的是原文，不带垫进去的软换行。
private final class UDLongTextView: UITextView {
    override func copy(_ sender: Any?) {
        guard selectedRange.length > 0 else { return super.copy(sender) }
        UIPasteboard.general.string = UDSoftBreaks.original(textStorage.attributedSubstring(from: selectedRange))
    }
}

extension UDLongTextRepresentable: UIViewRepresentable {
    /// 已放进去的内容，理由同 macOS 那边的 `UDLongTextScrollView.applied`。
    final class Coordinator { var applied: (text: String, font: UIFont, color: Color)? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UDLongTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textContainer.lineFragmentPadding = 0
        view.contentInsetAdjustmentBehavior = .never
        // 放得下时不回弹、不拦手势，外层消息流照常能滚。
        view.bounces = false
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        let containerInset = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        if uiView.textContainerInset != containerInset { uiView.textContainerInset = containerInset }
        if let applied = context.coordinator.applied,
           applied.text == text, applied.font == font, applied.color == color { return }
        context.coordinator.applied = (text, font, color)
        var attributes = UDTextMeasure.attributes(font: font)
        attributes[.foregroundColor] = UIColor(color)
        uiView.attributedText = UDSoftBreaks.display(text, attributes: attributes)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        size(for: proposal)
    }
}
#endif
