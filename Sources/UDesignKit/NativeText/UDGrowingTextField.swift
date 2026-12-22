// AppKit 专属组件：iOS 目标（uTermMobile 只消费 Tokens 层）整文件跳过。
#if os(macOS)
import AppKit
import SwiftUI

/// 纵向增长的输入框：`minLines` 起、长到 `maxLines` 行封顶，再多就在框里滚。↩ 提交、⌥↩ 换行、esc 退出。
///
/// 顶替 `TextField(axis: .vertical).lineLimit(minLines...maxLines)`：那个每按一键都把全文量一遍，
/// 输入框里贴了 10KB 日志时每键 28ms、100KB 时 125ms。这里只量开头几行（见 `UDTextMeasure`）。
///
/// 仍是 `NSTextField` + field editor，不换成 `NSTextView`：调用方（uTable 的 `/` 菜单按键拦截、本包的
/// `SlashKeyInterceptor`）靠「哪个 `NSTextField` 有 `currentEditor()`」认正在编辑的是不是这个输入框。
struct UDGrowingTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var fontSize: CGFloat
    var minLines: Int
    var maxLines: Int
    var onSubmit: () -> Void
    var onExit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = UDGrowingNSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = false
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.textColor = NSColor(UD.text)
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        let font = NSFont.systemFont(ofSize: fontSize)
        if field.font != font { field.font = font }
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        if field.isEnabled != context.environment.isEnabled { field.isEnabled = context.environment.isEnabled }
        coordinator.pushIfChanged(text, to: field)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let width = min(max(proposal.width ?? 200, 0), 10_000)
        let font = NSFont.systemFont(ofSize: fontSize)
        let line = UDTextMeasure.lineHeight(font)
        let height = UDTextMeasure.height(of: text, font: font, width: width,
                                          cap: line * CGFloat(maxLines))
        return CGSize(width: width, height: max(height, line * CGFloat(minLines)))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: UDGrowingTextField
        /// 输入框与绑定最后一次对齐时的文字。绑定与它不同才是外面改的（发送后清空、`/` 命令回填），才写回输入框。
        private var synced = ""

        init(_ parent: UDGrowingTextField) { self.parent = parent }

        func pushIfChanged(_ text: String, to field: NSTextField) {
            guard text != synced else { return }
            synced = text
            let editor = field.currentEditor()
            let caretWasAtEnd = editor.map { NSMaxRange($0.selectedRange) >= ($0.string as NSString).length } ?? true
            let caret = editor?.selectedRange.location ?? 0
            field.stringValue = text
            guard let editor = field.currentEditor() else { return }
            let end = (editor.string as NSString).length
            editor.selectedRange = NSRange(location: caretWasAtEnd ? end : min(caret, end), length: 0)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            synced = field.stringValue
            parent.text = synced
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onExit()
                return true
            default:
                return false
            }
        }
    }
}

/// 高度由 `UDGrowingTextField.sizeThatFits` 定，自己不报固有尺寸：`NSTextField` 默认的那份要把全文排一遍。
private final class UDGrowingNSTextField: NSTextField {
    /// `NSTextFieldCell` 画文字时左右各缩 2pt。报成对齐矩形之外的部分，SwiftUI 就按文字而不是按框对齐，
    /// 和原来的 `TextField` 一样左右顶到头。
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2) }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}
#endif
