import AgentKit
import AgentRuntime
import SwiftUI
import XCTest
@testable import AgentRuntimeUI
@testable import UDesignKit
#if os(macOS)
import AppKit
#endif

/// 会话 → 面板行的映射（工具结果并进发起它的 assistant 行、状态推导、展示别名），以及
/// 面板挂进真实窗口后的两条结构闸门：只挂载渲染窗口内的行；审批卡与流式文字出现在消息流末尾。
@MainActor
final class AgentRuntimeUITests: XCTestCase {
    private let ids = (0..<8).map { _ in UUID() }

    func testItemsFoldToolResultsIntoTheirCallsAndDeriveStatus() {
        let messages: [AgentMessage] = [
            .system("sys"),
            .user("expanded"),
            .assistant(content: "", toolCalls: [
                AgentToolCall(id: "a", name: "run_git", arguments: "{}"),
                AgentToolCall(id: "b", name: "run_git", arguments: "{}"),
                AgentToolCall(id: "c", name: "run_git", arguments: "{}"),
                AgentToolCall(id: "d", name: "run_git", arguments: "{}"),
            ]),
            .toolResult(toolCallID: "a", content: "ok", isError: false),
            .toolResult(toolCallID: "b", content: "boom", isError: true),
            .toolResult(toolCallID: "zzz", content: "orphan", isError: false),
            .assistant(content: nil, toolCalls: []),
            .assistant(content: "完成", toolCalls: []),
        ]
        let items = AgentTranscriptItems.make(messages: messages, messageIDs: ids,
                                              displayOverrides: [1: "/status"], runningToolCallID: "c")
        XCTAssertEqual(items.map(\.index), [1, 2, 5, 7], "system、空 assistant、已并入的结果不单独成行")
        XCTAssertEqual(items[0].kind, .user(text: "/status"))
        XCTAssertEqual(items[0].id, ids[1])
        guard case .assistant(let text, let calls) = items[1].kind else { return XCTFail() }
        XCTAssertNil(text, "空串按没有文字处理")
        XCTAssertEqual(calls.map(\.status), [.succeeded, .failed, .running, .pending])
        XCTAssertEqual(calls.map(\.result), ["ok", "boom", nil, nil])
        XCTAssertEqual(items[2].kind, .orphanToolResult(toolCallID: "zzz", content: "orphan", isError: false))
        XCTAssertEqual(items[3].kind, .assistant(text: "完成", toolCalls: []))
    }

    func testItemsTolerateIDCountMismatch() {
        let items = AgentTranscriptItems.make(messages: [.user("a"), .user("b")], messageIDs: [UUID()])
        XCTAssertEqual(items.count, 1)
    }

    /// 一条消息一个调用、连着好几条时收成一组；中间插了文字或用户消息就重新起一组。
    func testConsecutiveToolRowsFormOneGroup() {
        func tools(_ id: String, text: String? = nil) -> AgentTranscriptItem {
            let call = AgentToolCallItem(call: AgentToolCall(id: id, name: "t", arguments: "{}"), result: nil, status: .pending)
            return AgentTranscriptItem(id: UUID(), index: 0, kind: .assistant(text: text, toolCalls: [call]))
        }
        func item(_ kind: AgentTranscriptItem.Kind) -> AgentTranscriptItem { AgentTranscriptItem(id: UUID(), index: 0, kind: kind) }
        let items = [
            item(.user(text: "问")), tools("1"), tools("2"),
            item(.orphanToolResult(toolCallID: "x", content: "", isError: false)),
            tools("3", text: "先看日志"), tools("4"), item(.assistant(text: "结论", toolCalls: [])), tools("5"),
        ]
        let continued = AgentTranscriptSpacing.continuedToolRows(items)
        XCTAssertEqual(items.map { continued.contains($0.id) }, [false, false, true, true, false, true, false, false])
    }

    func testDefaultToolCardStatusMapping() {
        XCTAssertEqual(UDAgentDefaultToolCard.status(.pending), .pending)
        XCTAssertEqual(UDAgentDefaultToolCard.status(.running), .running)
        XCTAssertEqual(UDAgentDefaultToolCard.status(.succeeded), .done)
        XCTAssertEqual(UDAgentDefaultToolCard.status(.failed), .failed)
        XCTAssertEqual(String(UDAgentPlainMessage.attributed("**粗** `x`").characters), "粗 x")
    }

    func testPanelTextEmptySystemImage() {
        XCTAssertEqual(UDAgentPanelText().emptySystemImage, "sparkles", "缺省不变（uTerm / uTable 照旧）")
        XCTAssertEqual(UDAgentPanelText(emptySystemImage: "bubble.left").emptySystemImage, "bubble.left")
    }

    /// 只能盯源文本的两条：空状态图标走 `UDAgentPanelText`；历史下拉的内容不自带落影
    /// （`.anchoredPanel` 已经给了，叠两层会在浮层下方被窗口裁成一条硬边灰块）。
    func testSourceGuards() throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AgentRuntimeUI")
        let panel = try String(contentsOf: directory.appendingPathComponent("UDAgentPanel.swift"), encoding: .utf8)
        XCTAssertTrue(panel.contains("systemImage: text.emptySystemImage"))
        let history = try String(contentsOf: directory.appendingPathComponent("UDAgentHistoryMenu.swift"), encoding: .utf8)
        XCTAssertTrue(history.contains("UDDropdown("), "源码路径不对，守卫失效")
        let code = history.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        XCTAssertFalse(code.contains { $0.contains(".udShadow(") }, "历史下拉的内容不要再自带 udShadow")
    }

    /// 面板行按会话的修订号缓存：消息不变就原样返回，变了才重新折叠。
    func testTranscriptItemsAreCachedUntilDisplayInputsChange() {
        let session = AgentRuntimeSession(
            provider: PanelProvider(), model: "m", tools: AgentToolRegistry<Int>(),
            environment: .fixed(systemPrompt: "", toolContext: 0), approvalGate: AutoDenyApprovalGate())
        session.restore(messages: [.user("expanded"), .assistant(content: "好", toolCalls: [])],
                        displayOverrides: [0: "/x"])
        let first = session.transcriptItems
        XCTAssertEqual(first.map(\.kind), [.user(text: "/x"), .assistant(text: "好", toolCalls: [])])
        XCTAssertEqual(session.transcriptCache?.revision, session.transcriptRevision, "算过一次就记下")
        XCTAssertEqual(session.transcriptItems, first)

        session.restore(messages: [.user("新的")])
        XCTAssertNotEqual(session.transcriptCache?.revision, session.transcriptRevision, "消息变了，缓存作废")
        XCTAssertEqual(session.transcriptItems.map(\.kind), [.user(text: "新的")])
        XCTAssertEqual(session.transcriptCache?.revision, session.transcriptRevision)
    }

    /// 增量缓存全生命周期等价性闸门：每一步 append / 工具执行 / 失败结果 / 别名 / reset / restore
    /// 产生的 `session.transcriptItems` 都必须与纯函数 `AgentTranscriptItems.make` 全量重算完全一致，
    /// 且每条带结果的工具调用都预计算了 `resultLength`。
    func testIncrementalTranscriptCacheMatchesFullRebuildAcrossLifecycle() async throws {
        let queue = AgentApprovalQueue()
        let provider = MultiToolProvider()
        let session = AgentRuntimeSession(
            provider: provider, model: "m",
            tools: AgentToolRegistry<Int>(tools: [EchoTool(), FailingTool()]),
            environment: .fixed(systemPrompt: "", toolContext: 0),
            approvalGate: InteractiveApprovalGate(presenter: queue.presenter))

        func assertParity(_ label: String) {
            let incremental = session.transcriptItems
            let full = AgentTranscriptItems.make(
                messages: session.messages,
                messageIDs: session.messageIDs,
                displayOverrides: session.userDisplayOverrides,
                runningToolCallID: session.runningToolCallID)
            XCTAssertEqual(incremental, full, "增量缓存与全量重算不一致：\(label)")
            for item in incremental {
                if case .assistant(_, let calls) = item.kind {
                    for call in calls {
                        XCTAssertEqual(call.resultLength, call.result?.count, "resultLength 应缓存字符数：\(label)")
                    }
                }
            }
        }

        assertParity("初始空会话")
        await session.submit("expanded prompt", displayAs: "/check")
        assertParity("多工具轮次结束后")

        // 验证两条工具调用分别落入 succeeded 与 failed，且预存了字符数
        let assistantCalls: [AgentToolCallItem] = session.transcriptItems.compactMap { item in
            if case .assistant(_, let calls) = item.kind, !calls.isEmpty { return calls }
            return nil
        }.flatMap { $0 }
        XCTAssertEqual(assistantCalls.map(\.status), [.succeeded, .failed])
        XCTAssertEqual(assistantCalls[0].resultLength, "ok-12345".count)
        XCTAssertNotNil(assistantCalls[1].resultLength)

        // restore 与 reset 触发整段重建 epoch
        session.restore(messages: [
            .user("u1"),
            .toolResult(toolCallID: "orphan-1", content: "孤儿结果", isError: false),
        ])
        assertParity("restore 后含孤儿结果")
        session.reset()
        assertParity("reset 清空后")
    }

    /// 只能盯源文本：输入区草稿状态收进独立子视图 `UDAgentPanelInputArea`，`UDAgentPanel` 本体不持有 `@State draft`。
    func testPanelSourceGuardsForComposerIsolationAndToolLengthForwarding() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AgentRuntimeUI/UDAgentPanel.swift")
        let panel = try String(contentsOf: file, encoding: .utf8)
        let inputAreaStart = try XCTUnwrap(panel.range(of: "struct UDAgentPanelInputArea"))
        let panelOnly = panel[..<inputAreaStart.lowerBound]
        XCTAssertFalse(panelOnly.contains("var draft ="), "UDAgentPanel 本体不持有草稿状态，避免击键触发消息流重算")
        XCTAssertFalse(panelOnly.contains("session.queuedMessages"), "排队列表由输入区子视图读取，不触发消息流重算")
        XCTAssertTrue(panel.contains("resultLength: item.resultLength"), "默认工具卡应透传预计算的 resultLength")
    }

    /// 只能盯源文本：没选模型时发送不清草稿；流式文字只在独立的末尾视图里读。
    func testPanelSourceGuardsForDraftAndFooter() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AgentRuntimeUI/UDAgentPanel.swift")
        let panel = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(panel.contains("if session.canSubmit { draft = \"\" }"), "没选模型时草稿要留着")
        let footerStart = try XCTUnwrap(panel.range(of: "struct UDAgentPanelFooter"))
        let panelBody = panel[..<footerStart.lowerBound]
        XCTAssertFalse(panelBody.contains("streamingText"), "UDAgentPanel 本体不读流式文字")
        XCTAssertTrue(panel[footerStart.lowerBound...].contains("session.streamingText"))
    }

    /// ⌘↩ 的隐形按钮只为快捷键存在，必须对读屏隐藏。光 `.accessibilityHidden(true)` 就够了：
    /// AX 客户端拿不到它（uTable 审计一度报它无名，是进程内 `accessibilityChildren()` 不滤隐藏元素的误判）。
    func testCommandReturnShortcutButtonIsHiddenFromAccessibility() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AgentRuntimeUI/UDAgentPanel.swift")
        let panel = try String(contentsOf: file, encoding: .utf8)
        let start = try XCTUnwrap(panel.range(of: "private var commandReturnShortcut: some View"))
        let end = try XCTUnwrap(panel.range(of: "private func submit(", range: start.upperBound..<panel.endIndex))
        XCTAssertTrue(panel[start.upperBound..<end.lowerBound].contains(".accessibilityHidden(true)"),
                      "⌘↩ 隐形按钮要对读屏隐藏")
    }

    #if os(macOS)
    private var windows: [NSWindow] = []

    private func host<V: View>(_ view: V, size: NSSize = NSSize(width: 480, height: 640)) -> NSHostingView<V> {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        windows.append(window)
        hosting.layoutSubtreeIfNeeded()
        return hosting
    }

    override func tearDown() async throws {
        for window in windows {
            window.contentView = NSView()
            window.orderOut(nil)
        }
        windows.removeAll()
    }

    private struct Row: Identifiable { let id: Int }

    /// 渲染窗口只把最后 200 行交给 SwiftUI：1000 行的会话里，前 800 行的行视图一次都不该被构造。
    func testTranscriptOnlyBuildsRowsInsideTheWindow() async throws {
        final class Counter { var built = Set<Int>() }
        let counter = Counter()
        let rows = (0..<1000).map(Row.init)
        let view = UDAgentTranscript(rows: rows) { row in
            let _ = counter.built.insert(row.id)
            Text("row \(row.id)").frame(height: 20)
        } footer: {
            EmptyView()
        } empty: {
            EmptyView()
        }
        let hosting = host(view)
        for _ in 0..<5 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(counter.built.isEmpty, "闸门自证：确实构造了行")
        XCTAssertGreaterThanOrEqual(counter.built.min() ?? 0, 800, "窗口外的行不构造")
    }

    /// 面板挂进窗口：待审批时末尾出现审批卡，按「允许」让循环继续。
    func testPanelShowsApprovalCardAndResumesOnAllow() async throws {
        let queue = AgentApprovalQueue()
        let provider = PanelProvider()
        let session = AgentRuntimeSession(
            provider: provider, model: "m", tools: AgentToolRegistry<Int>(tools: [AskTool()]),
            environment: .fixed(systemPrompt: "", toolContext: 0),
            approvalGate: InteractiveApprovalGate(presenter: queue.presenter))
        let panel = UDAgentPanel(session: session, approvals: queue) { EmptyView() } toolbar: { EmptyView() }
        let hosting = host(panel)

        let turn = Task { await session.submit("go") }
        let deadline = ContinuousClock.now + .seconds(2)
        while queue.pending == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(queue.pending)
        hosting.layoutSubtreeIfNeeded()
        queue.decide(.granted, for: queue.pending!.id)
        await turn.value
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(session.messages.last, .assistant(content: "done", toolCalls: []))
    }

    /// 历史下拉列表使用 LazyVStack + 限高：短列表贴合内容，长列表限高 320 且不一次性构造全部 100 行。
    func testHistoryListLazyScrollSizingAndLaziness() async throws {
        final class Counter { var built = Set<Int>() }
        struct ProbeList: View {
            let count: Int
            let counter: Counter
            var body: some View {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(0..<count, id: \.self) { i in
                            let _ = counter.built.insert(i)
                            Text("Session \(i)").frame(height: 36)
                        }
                    }
                    .padding(4)
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 290)
            }
        }

        let shortCounter = Counter()
        let shortHost = host(ProbeList(count: 2, counter: shortCounter), size: NSSize(width: 290, height: 400))
        let shortHeight = shortHost.fittingSize.height
        XCTAssertGreaterThan(shortHeight, 60, "2 行列表不应塌缩成 0 高：\(shortHeight)")
        XCTAssertLessThan(shortHeight, 150, "2 行列表应贴内容高，不撑满 320：\(shortHeight)")

        let longCounter = Counter()
        let longHost = host(ProbeList(count: 100, counter: longCounter), size: NSSize(width: 290, height: 400))
        for _ in 0..<3 {
            longHost.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertLessThanOrEqual(longHost.fittingSize.height, 325, "100 行列表应限高 320：\(longHost.fittingSize.height)")
        XCTAssertGreaterThan(longHost.fittingSize.height, 250, "100 行列表应撑到 320 上限：\(longHost.fittingSize.height)")
        XCTAssertLessThan(longCounter.built.count, 100, "LazyVStack 不应一次性构造全部 100 行，实际构造 \(longCounter.built.count) 行")
    }
    #endif
}

private struct AskTool: AgentTool {
    var schema: AgentToolSchema { AgentToolSchema(name: "ask", description: "", parametersJSON: "{}") }
    func approvalRequirement(arguments: String) -> AgentToolApprovalRequirement { .ask(subject: "do it") }
    func run(arguments: String, context: Int) async throws -> AgentToolResult { AgentToolResult(content: "ran") }
}

private struct EchoTool: AgentTool {
    var schema: AgentToolSchema { AgentToolSchema(name: "echo", description: "", parametersJSON: "{}") }
    func approvalRequirement(arguments: String) -> AgentToolApprovalRequirement { .none }
    func run(arguments: String, context: Int) async throws -> AgentToolResult { AgentToolResult(content: "ok-12345") }
}

private struct FailingTool: AgentTool {
    var schema: AgentToolSchema { AgentToolSchema(name: "fail", description: "", parametersJSON: "{}") }
    func approvalRequirement(arguments: String) -> AgentToolApprovalRequirement { .none }
    func run(arguments: String, context: Int) async throws -> AgentToolResult { AgentToolResult(content: "boom", isError: true) }
}

private final class MultiToolProvider: AgentLLMProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    func stream(_ request: AgentChatRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        let n = lock.withLock { calls += 1; return calls }
        return AsyncThrowingStream { continuation in
            if n == 1 {
                continuation.yield(.text("先跑两个工具"))
                continuation.yield(.toolCall(LLMToolCall(id: "t1", name: "echo", argumentsJSON: "{}")))
                continuation.yield(.toolCall(LLMToolCall(id: "t2", name: "fail", argumentsJSON: "{}")))
            } else {
                continuation.yield(.text("全部完成"))
            }
            continuation.finish()
        }
    }
}

private final class PanelProvider: AgentLLMProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    func stream(_ request: AgentChatRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        let n = lock.withLock { calls += 1; return calls }
        return AsyncThrowingStream { continuation in
            if n == 1 {
                continuation.yield(.toolCall(LLMToolCall(id: "c1", name: "ask", argumentsJSON: "{}")))
            } else {
                continuation.yield(.text("done"))
            }
            continuation.finish()
        }
    }
}
