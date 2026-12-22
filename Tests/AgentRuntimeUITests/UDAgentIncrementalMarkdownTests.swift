#if os(macOS)
import AgentKit
import AgentRuntime
import AppKit
import SwiftData
import SwiftUI
import XCTest
@testable import AgentRuntimeUI

/// 缺省消息正文的增量渲染、与原先 `Text` 的版式一致，以及历史预览的后台查询。
@MainActor
final class UDAgentIncrementalMarkdownTests: XCTestCase {
    private static let reply = """
    先看 **结论**：`upstream` 超时，见 [文档](https://example.com/a)。
    第二行接着说 *重点*。

    ```nginx
    location / {

        proxy_pass http://app;
    }
    ```

    - 列表一
    - 列表二 snake_case_name 与 2 * 3

    最后一段 ~~删掉~~ 完。
    """

    /// 一个字一个字地吐，每一步的显示都要和一次性渲染全文相同。
    func testStreamingMatchesRenderingTheWholeText() {
        var markdown = UDAgentIncrementalMarkdown()
        let shown = NSMutableAttributedString()
        var partial = ""
        for character in Self.reply {
            partial.append(character)
            guard let edit = markdown.update(to: partial) else { return XCTFail("内容变了必须有更新") }
            shown.replaceCharacters(in: NSRange(location: edit.location, length: shown.length - edit.location),
                                    with: edit.replacement)
            XCTAssertEqual(shown.string, String(UDAgentPlainMessage.attributed(partial).characters))
        }
        XCTAssertTrue(shown.isEqual(to: UDAgentIncrementalMarkdown.render(Self.reply)), "字体、链接等属性也要一致")
        XCTAssertNil(markdown.update(to: partial), "没变就不动文本存储")
    }

    /// 前面的段落定稿后不再重做；改动落在定稿部分（换了一条消息）时整段重来。
    func testOnlyTheUnsettledTailIsReplaced() throws {
        var markdown = UDAgentIncrementalMarkdown()
        let head = String(repeating: "一段**文字**。\n\n", count: 50)
        _ = markdown.update(to: head + "末")
        XCTAssertEqual(markdown.settledBytes, head.utf8.count)
        let edit = try XCTUnwrap(markdown.update(to: head + "末尾"))
        XCTAssertEqual(edit.replacement.string, "末尾")
        XCTAssertGreaterThan(edit.location, 0)
        let other = try XCTUnwrap(markdown.update(to: "另一条"))
        XCTAssertEqual(other.location, 0)
        XCTAssertEqual(other.replacement.string, "另一条")
    }

    /// 没闭合的行内代码不能当成定稿：后面的反引号会回头改变它的含义。
    func testOpenCodeSpanBlocksSettling() {
        XCTAssertEqual(UDAgentIncrementalMarkdown.settledPrefix(of: "```\na\n\nb"[...].utf8), 0)
        XCTAssertEqual(UDAgentIncrementalMarkdown.settledPrefix(of: "a\n\nb"[...].utf8), 3)
        XCTAssertEqual(UDAgentIncrementalMarkdown.settledPrefix(of: "\\`a\n\nb"[...].utf8), 5)
    }

    func testHeightMatchesSwiftUIText() {
        func height(_ view: some View) -> CGFloat {
            NSHostingView(rootView: view.frame(width: 320).fixedSize(horizontal: false, vertical: true)).fittingSize.height
        }
        for sample in ["一行", "两行\n第二行", "一段。\n\n又一段。", Self.reply, String(repeating: "会折行的中英文 mixed text ", count: 20)] {
            let old = height(Text(UDAgentPlainMessage.attributed(sample)).font(.system(size: 12.5)).lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading))
            XCTAssertEqual(height(UDAgentPlainMessage(sample)), old, accuracy: 3, sample)
        }
    }

    /// 宿主按理想尺寸定窗时（没给宽度），正文不能报出一个撑爆窗口的宽。
    func testIdealWidthIsReasonable() {
        XCTAssertLessThanOrEqual(NSHostingView(rootView: UDAgentPlainMessage("一行")).fittingSize.width, 400)
    }

    func testPreviewsMatchTheModelProperty() async throws {
        let schema = Schema([ChatSession.self, ChatMessageRecord.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let store = AgentChatStore(context: ModelContext(container))
        for index in 0..<3 {
            store.startNewChat()
            store.record(.user("问题 \(index)"), display: nil, scopeID: nil)
            store.record(.assistant(content: "答", toolCalls: []), display: nil, scopeID: nil)
            store.record(.user("展开的长 prompt"), display: index == 1 ? "/explain" : nil, scopeID: nil)
        }
        let empty = ChatSession(title: "空")
        store.context.insert(empty)
        try store.context.save()

        let sessions = store.sessions(scopeID: nil)
        XCTAssertEqual(sessions.count, 4)
        let previews = await store.previews(for: sessions)
        for session in sessions {
            XCTAssertEqual(previews[session.persistentModelID] ?? "", session.preview)
        }
        XCTAssertTrue(previews.values.contains("/explain"))
    }
}
#endif
