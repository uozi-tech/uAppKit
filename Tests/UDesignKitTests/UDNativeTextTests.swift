#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// 原生文本部件（`Sources/UDesignKit/NativeText`）：版式与行为要和被顶替的 SwiftUI 控件一致，
/// 且代价不随全文长度涨。
@MainActor
final class UDNativeTextTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        await MainActor.run {
            for window in windows {
                window.contentView = NSView()
                window.orderOut(nil)
            }
            windows.removeAll()
        }
    }

    @Observable
    final class Model {
        var text = ""
        var focusRequest: Bool?
        var focused = false
        var submits = 0
        var exits = 0
        var enabled = true
    }

    private func mount<V: View>(_ view: V, size: NSSize = NSSize(width: 360, height: 400)) -> (NSWindow, NSView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 60, y: 60), size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .topLeading))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        windows.append(window)
        pump()
        return (window, host)
    }

    private func pump(_ seconds: TimeInterval = 0.05) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        windows.last?.contentView?.layoutSubtreeIfNeeded()
    }

    private func waitUntil(_ condition: () -> Bool) -> Bool {
        for _ in 0..<60 {
            if condition() { return true }
            pump(0.02)
        }
        return condition()
    }

    private func descendants<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.subviews.flatMap { sub in ((sub as? T).map { [$0] } ?? []) + descendants(type, in: sub) }
    }

    private func fittingHeight<V: View>(_ view: V, width: CGFloat) -> CGFloat {
        NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true)).fittingSize.height
    }

    private static let log = "2026-12-22 10:11:12 worker[1234]: GET /api/v1/items?id=42 200 13ms 中文日志\n"

    // MARK: - 输入框

    /// 高度与原来的 `TextField(axis: .vertical).lineLimit(min...max)` 一致。
    func testGrowingFieldHeightMatchesSwiftUITextField() {
        let samples = ["", "一行", "两行\n第二行", "a\nb\nc\nd", "末尾换行\n",
                       String(repeating: "会自动折行的一长段文字 with latin words ", count: 6),
                       String(repeating: Self.log, count: 3), String(repeating: "x\n", count: 30),
                       String(repeating: Self.log, count: 200)]
        for (index, sample) in samples.enumerated() {
            for size in [12.5, 13, 14] as [CGFloat] {
                let old = fittingHeight(
                    TextField("p", text: .constant(sample), axis: .vertical).textFieldStyle(.plain)
                        .font(UD.font(size)).lineLimit(2...8), width: 310)
                let new = fittingHeight(
                    UDGrowingTextField(text: .constant(sample), placeholder: "p", fontSize: size,
                                       minLines: 2, maxLines: 8, onSubmit: {}, onExit: {}), width: 310)
                XCTAssertEqual(new, old, accuracy: 1.5, "样本 \(index)，字号 \(size)")
            }
        }
    }

    /// 量出来的高度就是 `NSTextField` 真排出来的高度，任何宽度下末行都不会被裁半截。
    func testGrowingFieldHeightMatchesItsOwnLayout() throws {
        let sample = String(repeating: "会自动折行的一长段文字 with latin words ", count: 3)
        for width in stride(from: 250.0, through: 330, by: 7) {
            let (_, host) = mount(UDGrowingTextField(text: .constant(sample), placeholder: "", fontSize: 13, minLines: 1,
                                                     maxLines: 20, onSubmit: {}, onExit: {}).frame(width: width))
            let field = try XCTUnwrap(descendants(NSTextField.self, in: host).first)
            let real = try XCTUnwrap(field.cell).cellSize(forBounds: NSRect(x: 0, y: 0, width: field.frame.width, height: 10_000))
            XCTAssertEqual(field.frame.height, real.height, accuracy: 1, "宽度 \(width)")
        }
    }

    private struct FieldHost: View {
        @Bindable var model: Model
        @FocusState private var focused: Bool
        var body: some View {
            UDAgentComposer(text: $model.text, placeholder: "p", canSend: !model.text.isEmpty, canStop: true, focus: $focused,
                            onSend: { model.submits += 1 }, onStop: { model.exits += 1 })
                .disabled(!model.enabled)
                .onChange(of: focused) { _, now in model.focused = now }
                .onChange(of: model.focusRequest) { _, wanted in if let wanted { focused = wanted } }
        }
    }

    private func focusedEditor(_ model: Model, _ host: NSView, _ window: NSWindow) throws -> (NSTextField, NSTextView) {
        let field = try XCTUnwrap(descendants(NSTextField.self, in: host).first { $0.isEditable })
        model.focusRequest = true
        XCTAssertTrue(waitUntil { field.currentEditor() != nil && model.focused }, "FocusState 应能让输入框进入编辑")
        return (field, try XCTUnwrap(field.currentEditor() as? NSTextView))
    }

    func testComposerKeyboardAndBinding() throws {
        let model = Model()
        let (window, host) = mount(FieldHost(model: model))
        let (field, editor) = try focusedEditor(model, host, window)

        editor.insertText("hello", replacementRange: editor.selectedRange())
        XCTAssertEqual(model.text, "hello")
        pump()   // 真实按键之间总隔着一轮更新，`canSend` 才跟得上

        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(model.submits, 1)
        XCTAssertEqual(model.text, "hello", "↩ 只提交，不插换行")
        XCTAssertNotNil(field.currentEditor(), "提交后留在编辑态")

        editor.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
        XCTAssertEqual(model.text, "hello\n", "⌥↩ 换行")

        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(model.exits, 1)

        // 外面改文字：命令回填时光标落到末尾，发送后清空时占位要回来。
        model.text = "/explain "
        XCTAssertTrue(waitUntil { field.stringValue == "/explain " })
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 9, length: 0))
        model.text = ""
        XCTAssertTrue(waitUntil { field.stringValue.isEmpty })
        XCTAssertNotNil(field.currentEditor())

        model.focusRequest = false
        XCTAssertTrue(waitUntil { field.currentEditor() == nil && !model.focused })
        model.enabled = false
        XCTAssertTrue(waitUntil { !field.isEnabled })
    }

    /// 输入法组字期间，绑定回写不能把没上屏的字冲掉。
    func testComposerKeepsMarkedText() throws {
        let model = Model()
        let (window, host) = mount(FieldHost(model: model))
        let (_, editor) = try focusedEditor(model, host, window)
        editor.insertText("你好", replacementRange: editor.selectedRange())
        editor.setMarkedText("shi", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        pump()
        XCTAssertTrue(editor.hasMarkedText())
        editor.insertText("世", replacementRange: NSRange(location: NSNotFound, length: 0))
        pump()
        XCTAssertEqual(model.text, "你好世")
        XCTAssertEqual(editor.string, "你好世")
    }

    /// 超过最多行数后在框里滚：光标所在行必须看得见。
    func testComposerScrollsCaretIntoViewBeyondMaxLines() throws {
        let model = Model()
        model.text = String(repeating: "行\n", count: 40)
        let (window, host) = mount(FieldHost(model: model))
        let (field, editor) = try focusedEditor(model, host, window)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText("末尾", replacementRange: editor.selectedRange())
        pump()
        let caret = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
        let frame = window.convertToScreen(field.convert(field.bounds, to: nil))
        XCTAssertTrue(frame.insetBy(dx: -4, dy: -4).contains(NSPoint(x: caret.minX, y: caret.midY)),
                      "光标 \(caret) 应在输入框 \(frame) 里")
    }

    // MARK: - 多行编辑器

    private struct AreaHost: View {
        @Bindable var model: Model
        var body: some View {
            UDTextArea(label: "说明", placeholder: "可选", text: $model.text).disabled(!model.enabled)
        }
    }

    func testTextAreaEditsSyncAndNaming() throws {
        let model = Model()
        model.text = "one"
        let (window, host) = mount(AreaHost(model: model))
        let editor = try XCTUnwrap(descendants(NSTextView.self, in: host).first)
        XCTAssertEqual(editor.string, "one")
        XCTAssertEqual(editor.accessibilityLabel(), "说明")
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        editor.insertText("\ntwo", replacementRange: editor.selectedRange())
        XCTAssertEqual(model.text, "one\ntwo")
        XCTAssertTrue(editor.undoManager?.canUndo == true, "要能撤销")
        model.text = "reset"
        XCTAssertTrue(waitUntil { editor.string == "reset" })
        model.enabled = false
        XCTAssertTrue(waitUntil { !editor.isEditable })
    }

    func testTextAreaHeightMatchesTextEditor() {
        for sample in ["", "a\nb", String(repeating: Self.log, count: 40)] {
            func framed(_ editor: some View) -> some View {
                editor.padding(.horizontal, 9).padding(.vertical, 10).frame(minHeight: 76, maxHeight: 180)
            }
            let old = fittingHeight(framed(TextEditor(text: .constant(sample)).font(UD.body)), width: 300)
            let new = fittingHeight(framed(UDPlainTextEditor(text: .constant(sample), fontSize: 13, monospaced: false)), width: 300)
            XCTAssertEqual(new, old, accuracy: 1.5, "长度 \(sample.count)")
        }
    }

    // MARK: - 只读长文本

    /// 短内容贴高、长内容封顶。
    func testLongTextHugsThenCaps() {
        let short = "a\nb\nc"
        let expected = fittingHeight(Text(short).font(UD.mono(11)), width: 300)
        XCTAssertEqual(fittingHeight(UDLongText(text: short, maxHeight: 110), width: 300), expected, accuracy: 1.5)
        XCTAssertEqual(fittingHeight(UDLongText(text: String(repeating: Self.log, count: 500), maxHeight: 110), width: 300), 110)
        XCTAssertEqual(fittingHeight(UDLongText(text: String(repeating: "长", count: 100_000), maxHeight: 110), width: 300), 110)
    }

    /// 1MB 输出首帧只排视口附近的行，不排全文。
    func testLongTextLaysOutOnlyTheViewport() throws {
        let output = String(repeating: Self.log, count: 1_000_000 / Self.log.utf8.count)
        let (window, host) = mount(UDToolCall(command: "cat log", status: .done(output: output)))
        window.displayIfNeeded()
        let view = try XCTUnwrap(descendants(NSTextView.self, in: host).first { $0.string.count > 10_000 })
        let layout = try XCTUnwrap(view.textLayoutManager, "必须留在 TextKit 2")
        var laidOut = 0
        layout.enumerateTextLayoutFragments(from: nil, options: []) { fragment in
            if fragment.state == .layoutAvailable { laidOut += 1 }
            return true
        }
        XCTAssertLessThan(laidOut, 500, "全文 \(output.count / Self.log.count) 行，首帧不该全排")
        XCTAssertFalse(view.isEditable)
        XCTAssertTrue(view.isSelectable)
    }

    /// 一整行的巨型 JSON 也只排视口：垫了软换行，而复制出来的仍是原文。
    func testHugeSingleLineIsSoftBrokenButCopiesVerbatim() throws {
        let json = String(repeating: #"{"path":"/a/b.swift","内容":"😀 1"},"#, count: 6_000)
        let (window, host) = mount(UDLongText(text: json, maxHeight: 110))
        window.displayIfNeeded()
        let view = try XCTUnwrap(descendants(UDLongTextView.self, in: host).first)
        let storage = try XCTUnwrap(view.textStorage)
        let longest = storage.string.split(separator: "\n").map(\.utf16.count).max() ?? 0
        XCTAssertLessThanOrEqual(longest, UDSoftBreaks.maxParagraph)

        view.selectAll(nil)
        let pasteboard = NSPasteboard(name: .init("UDNativeTextTests"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes([.string], owner: nil)
        XCTAssertTrue(view.writeSelection(to: pasteboard, type: .string))
        XCTAssertEqual(pasteboard.string(forType: .string), json)
    }

    func testSoftBreaksRoundTrip() {
        let long = String(repeating: "👩‍👩‍👧字x", count: 3_000)
        for sample in ["", "a\nb", long, "短\n" + long + "\n尾\n", String(repeating: "x", count: 4_000) + "\ny",
                       String(repeating: "x", count: 4_001), String(repeating: "\n", count: 5_000)] {
            let displayed = UDSoftBreaks.display(sample, attributes: [:])
            XCTAssertEqual(UDSoftBreaks.original(displayed), sample)
        }
        XCTAssertEqual(UDSoftBreaks.display("a\nb", attributes: [:]).string, "a\nb", "平常文本原样")
        XCTAssertFalse(UDSoftBreaks.display(long, attributes: [:]).string.split(separator: "\n").contains { $0.first != "👩‍👩‍👧" && $0.first != "字" && $0.first != "x" },
                       "不能从组合表情中间切开")
    }

    func testHeadStopsAtTheLimit() {
        XCTAssertEqual(UDTextMeasure.head(of: "a\nb\nc", maxLines: 2, maxUnits: 100).text, "a\nb\n")
        XCTAssertTrue(UDTextMeasure.head(of: "a\nb\nc", maxLines: 2, maxUnits: 100).isTruncated)
        XCTAssertFalse(UDTextMeasure.head(of: "a\nb", maxLines: 2, maxUnits: 100).isTruncated)
        XCTAssertEqual(UDTextMeasure.head(of: "😀😀😀", maxLines: 9, maxUnits: 4).text, "😀😀")
        XCTAssertEqual("短".udSingleLineHead, "短")
        XCTAssertLessThanOrEqual(String(repeating: "x", count: 5_000).udSingleLineHead.count, 1_000)
    }

    /// 同一种字体要拿到同一个对象：每次绘制都新要一个，系统偶尔给出坏的，那一块画不出来。
    func testFontsAreReused() {
        XCTAssertTrue(UDNSFont.mono(13, weight: .semibold) === UDNSFont.mono(13, weight: .semibold))
        XCTAssertTrue(UDTextStyle.body.nsFont === UDTextStyle.body.nsFont)
        XCTAssertFalse(UDNSFont.font(13) === UDNSFont.font(14))
        XCTAssertEqual(UDNSFont.digits(11).pointSize, 11)
    }
}
#endif
