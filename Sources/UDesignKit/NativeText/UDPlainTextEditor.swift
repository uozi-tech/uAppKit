// AppKit 专属组件：iOS 目标（uTermMobile 只消费 Tokens 层）整文件跳过。
#if os(macOS)
import AppKit
import SwiftUI

/// 多行纯文本编辑器，`UDTextArea` 的编辑区。铺满给它的空间，内容多了自己滚。
///
/// 顶替 SwiftUI 的 `TextEditor`（底下同样是 `NSTextView`，但每次按键都要在 SwiftUI 与文本存储之间
/// 来回对一遍全文：10KB 时每键 11ms，100KB 时 99ms）。
struct UDPlainTextEditor: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat
    var monospaced: Bool
    /// 读屏念的名字。直接设在文本视图上：挂 SwiftUI 的 `.accessibilityLabel` 会落到外面的滚动视图。
    var accessibilityName: String?

    private var font: NSFont {
        monospaced ? .monospacedSystemFont(ofSize: fontSize, weight: .regular) : .systemFont(ofSize: fontSize)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let editor = NSTextView(usingTextLayoutManager: true)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.textContainerInset = .zero
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textColor = NSColor(UD.text)
        editor.delegate = context.coordinator
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NSTextView else { return }
        let coordinator = context.coordinator
        coordinator.parent = self
        if editor.font != font { editor.font = font }
        let isEnabled = context.environment.isEnabled
        if editor.isEditable != isEnabled {
            editor.isEditable = isEnabled
            editor.isSelectable = isEnabled
        }
        if coordinator.accessibilityName != accessibilityName {
            coordinator.accessibilityName = accessibilityName
            editor.setAccessibilityLabel(accessibilityName)
        }
        coordinator.pushIfChanged(text, to: editor)
    }

    /// 同 `TextEditor`：给多高占多高；高度没定（放在滚动容器里）时按内容报理想高度，由外面的 `maxHeight` 封顶。
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = min(max(proposal.width ?? 200, 0), 10_000)
        if let height = proposal.height { return CGSize(width: width, height: min(max(height, 0), 10_000)) }
        // 左右各 5pt 是文本容器自带的行片段留白。
        return CGSize(width: width, height: UDTextMeasure.height(of: text, font: font, width: width - 10, cap: 2_000))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: UDPlainTextEditor
        var accessibilityName: String?
        /// 见 `UDGrowingTextField.Coordinator.synced`。
        private var synced = ""

        init(_ parent: UDPlainTextEditor) { self.parent = parent }

        func pushIfChanged(_ text: String, to editor: NSTextView) {
            guard text != synced else { return }
            synced = text
            let caretWasAtEnd = NSMaxRange(editor.selectedRange()) >= (editor.string as NSString).length
            let caret = editor.selectedRange().location
            editor.string = text
            // 撤销栈里记的是旧文字的范围，留着会撤出错位的内容。
            editor.undoManager?.removeAllActions(withTarget: editor.textStorage as Any)
            let end = (text as NSString).length
            editor.setSelectedRange(NSRange(location: caretWasAtEnd ? end : min(caret, end), length: 0))
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            synced = editor.string
            parent.text = synced
        }
    }
}
#endif
