#if os(macOS)
import AgentKit
import AgentRuntime
import AppKit
import SwiftData
import XCTest
@testable import AgentRuntimeUI
@testable import UDesignKit

/// AppKit 版助手面板：消息流的挂载、跟随与停住，发送、`/` 菜单、审批、排队、历史对话。
@MainActor
final class UDAgentPanelViewTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        await MainActor.run {
            windows.forEach { $0.contentView = nil; $0.orderOut(nil) }
            windows = []
        }
    }

    private func session(_ tools: [any AgentTool<Int>] = [], queue: AgentApprovalQueue = AgentApprovalQueue()) -> AgentRuntimeSession<Int> {
        AgentRuntimeSession(provider: PanelProvider(), model: "m", tools: AgentToolRegistry<Int>(tools: tools), environment: .fixed(systemPrompt: "", toolContext: 0),
                            approvalGate: InteractiveApprovalGate(presenter: queue.presenter))
    }

    private func host(_ view: NSView, size: NSSize = NSSize(width: 380, height: 600)) {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        window.contentView = root
        view.frame = root.bounds
        view.autoresizingMask = [.width, .height]
        root.addSubview(view)
        windows.append(window)
        settle(view)
    }

    private func settle(_ view: NSView, _ seconds: Double = 0.15) {
        view.window?.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        view.window?.layoutIfNeeded()
    }

    /// 异步测试里用：主队列里嵌套转 RunLoop 时，排着的主队列任务不会跑。
    private func rest(_ view: NSView) async throws {
        try await Task.sleep(for: .milliseconds(150))
        view.window?.layoutIfNeeded()
    }

    private func distanceToBottom<Row>(_ transcript: UDAgentTranscriptView<Row>) -> CGFloat {
        transcript.scroll.documentView!.frame.height - transcript.scroll.contentView.bounds.maxY
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { ([$0 as? T].compactMap { $0 }) + descendants(type, in: $0) }
    }

    // MARK: 消息流

    func testTranscriptStartsAtTheBottomAndOnlyBuildsVisibleRowsFirst() {
        struct Row: Identifiable, Equatable { let id: Int; var text: String }
        let transcript = UDAgentTranscriptView<Row>()
        var built = 0
        transcript.makeRow = { built += 1; return UDLabel($0.text, style: .reading) }
        let text = String(repeating: "一段比较长的回答，会折成好几行。", count: 12)
        transcript.show((0..<500).map { Row(id: $0, text: "\($0) " + text) })
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 400, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        window.contentView = transcript
        window.layoutIfNeeded()
        XCTAssertLessThan(built, 30, "打开时只建看得见的")
        XCTAssertEqual(distanceToBottom(transcript), 0, accuracy: 1)
        settle(transcript, 1.5)
        XCTAssertEqual(built, 200, "其余的空闲时补上，更早的不挂")
        XCTAssertEqual(distanceToBottom(transcript), 0, accuracy: 1, "补量不离开底部")
        XCTAssertTrue(transcript.earlierButton.title.contains("200"))

        // 放出更早的：停在原来看的那一行。
        transcript.scroll.contentView.scroll(to: .zero)
        settle(transcript)
        let first = transcript.hosts[300]!
        let before = first.frame.minY - transcript.scroll.contentView.bounds.minY
        transcript.earlierButton.onPress?()
        settle(transcript, 1.5)
        XCTAssertEqual(built, 400)
        XCTAssertEqual(first.frame.minY - transcript.scroll.contentView.bounds.minY, before, accuracy: 2, "正在看的那一行不跳")
    }

    func testTranscriptFollowsTheTailUntilTheUserScrollsAway() {
        let session = session()
        session.restore(messages: (0..<40).flatMap { [AgentMessage.user("问题 \($0)"), .assistant(content: String(repeating: "回答。", count: 40), toolCalls: [])] })
        let panel = UDAgentPanelView(session: session, approvals: AgentApprovalQueue())
        host(panel)
        settle(panel, 0.6)
        XCTAssertEqual(distanceToBottom(panel.transcript), 0, accuracy: 1)
        panel.footer.show(streaming: String(repeating: "流式输出的一段。\n\n", count: 30), pending: nil, status: nil)
        settle(panel)
        XCTAssertEqual(distanceToBottom(panel.transcript), 0, accuracy: 1, "停在底部就跟着走")

        let clip = panel.transcript.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 400))
        settle(panel)
        XCTAssertFalse(panel.transcript.followsTail)
        let offset = clip.bounds.minY
        panel.footer.show(streaming: String(repeating: "流式输出的一段。\n\n", count: 60), pending: nil, status: nil)
        settle(panel)
        XCTAssertEqual(clip.bounds.minY, offset, accuracy: 1, "往上翻了就停住")
    }

    func testResizingRewrapsTextWithoutGapsOrOverflow() {
        let session = session()
        session.restore(messages: [.user(String(repeating: "很长的一句提问", count: 20)), .assistant(content: String(repeating: "很长的一段回答 with English。", count: 30), toolCalls: [
            AgentToolCall(id: "a", name: "run_git", arguments: #"{"args":["log","--oneline","--graph","--decorate","--all"]}"#),
        ]), .toolResult(toolCallID: "a", content: "ok", isError: false)])
        let panel = UDAgentPanelView(session: session, approvals: AgentApprovalQueue())
        host(panel)
        for width in [280.0, 720, 380] {
            panel.window?.setContentSize(NSSize(width: width, height: 600))
            settle(panel, 0.3)
            XCTAssertEqual(panel.frame.width, width, "面板不撑住窗口")
            let hosts = session.transcriptItems.map { panel.transcript.hosts[$0.id]! }
            XCTAssertEqual(hosts[1].frame.minY - hosts[0].frame.maxY, AgentTranscriptSpacing.beforeGroup, accuracy: 0.5)
            for host in hosts {
                XCTAssertEqual(host.frame.width, width - 28, accuracy: 0.5)
                XCTAssertEqual(host.content!.frame.height, host.frame.height, accuracy: 0.5)
            }
            let bubble = descendants(UDSurfaceView.self, in: hosts[0])[0]
            XCTAssertGreaterThanOrEqual(bubble.frame.minX, 39.5)
            XCTAssertLessThanOrEqual(bubble.frame.maxX, width - 27.5)
        }
    }

    func testExpandingAToolCardPushesTheRowsBelow() {
        let session = session()
        session.restore(messages: [.assistant(content: nil, toolCalls: [AgentToolCall(id: "a", name: "read", arguments: #"{"path":"a"}"#)]),
                                   .toolResult(toolCallID: "a", content: (0..<20).map { "line \($0)" }.joined(separator: "\n"), isError: false), .user("然后呢")])
        let panel = UDAgentPanelView(session: session, approvals: AgentApprovalQueue())
        host(panel)
        let rows = session.transcriptItems.map { panel.transcript.hosts[$0.id]! }
        let before = rows[0].frame.height
        XCTAssertLessThan(before, 26)
        descendants(UDAgentToolTraceView.self, in: rows[0])[0].setExpanded(true)
        settle(panel)
        XCTAssertGreaterThan(rows[0].frame.height, before + 200)
        XCTAssertEqual(rows[1].frame.minY - rows[0].frame.maxY, AgentTranscriptSpacing.beforeGroup, accuracy: 0.5)
    }

    func testToolTraceExpandsWhenItFails() {
        let trace = UDAgentToolTraceView()
        trace.show(name: "run", arguments: "{}", status: .running)
        XCTAssertFalse(trace.isExpanded)
        trace.show(name: "run", arguments: "{}", result: "boom", status: .failed)
        XCTAssertTrue(trace.isExpanded)
        trace.setExpanded(false)
        trace.show(name: "run", arguments: "{}", result: "boom", status: .failed)
        XCTAssertFalse(trace.isExpanded, "用户收起之后不再强行展开")
    }

    // MARK: 输入

    private func type(_ text: String, into panel: UDAgentPanelView<Int>) {
        panel.composer.focus()
        panel.composer.editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(panel, 0.02)
    }

    func testSendingClearsTheDraftAndTheComposerGrows() async throws {
        let session = session()
        let panel = UDAgentPanelView(session: session, approvals: AgentApprovalQueue())
        host(panel)
        XCTAssertFalse(panel.composer.sendButton.isEnabled)
        XCTAssertNotNil(panel.transcript.emptyView?.window)
        let height = panel.composer.frame.height
        type("一行\n两行\n三行\n四行\n五行", into: panel)
        XCTAssertGreaterThan(panel.composer.frame.height, height + 30, "输入框随内容长高")
        XCTAssertTrue(panel.composer.sendButton.isEnabled)
        panel.composer.editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(panel.composer.text, "")
        for _ in 0..<200 where session.transcriptItems.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await rest(panel)
        XCTAssertEqual(session.transcriptItems.first?.kind, .user(text: "一行\n两行\n三行\n四行\n五行"))
        XCTAssertEqual(panel.composer.frame.height, height, accuracy: 1)
    }

    func testSlashMenuNavigatesAcceptsAndDismisses() {
        let panel = UDAgentPanelView(session: session(), approvals: AgentApprovalQueue())
        panel.slashCommands = SlashCommandMatcher(commands: ["status", "stash", "commit"].map { SlashCommand(trigger: $0, title: $0, subtitle: "", systemImage: "command") })
        var ran: [String] = []
        panel.onSlashCommand = { command, argument in ran.append("\(command.trigger)|\(argument)"); return .failed(hint: "还不行") }
        host(panel)
        type("/st", into: panel)
        XCTAssertFalse(panel.slashMenu.isHidden)
        XCTAssertEqual(panel.slashMenu.rows.map(\.item.trigger), ["status", "stash"])
        panel.composer.editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(panel.slashMenu.rows.map(\.isSelected), [false, true])
        panel.composer.editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(panel.slashMenu.isHidden)
        panel.composer.editor.doCommand(by: #selector(NSResponder.selectAll(_:)))
        type("/st", into: panel)
        XCTAssertTrue(panel.slashMenu.isHidden, "esc 之后同一段草稿不再弹")
        panel.composer.text = ""
        panel.composer.onChange?("")
        type("/co", into: panel)
        panel.composer.editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(panel.composer.text, "/commit ")
        type("fix", into: panel)
        panel.composer.editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(ran, ["commit|fix"])
        XCTAssertEqual(panel.composer.status, "还不行")
        XCTAssertEqual(panel.composer.text, "/commit fix", "没成功就留着草稿")
    }

    func testApprovalCardAppearsAndAllowResumes() async throws {
        let queue = AgentApprovalQueue()
        let session = session([AskTool()], queue: queue)
        let panel = UDAgentPanelView(session: session, approvals: queue)
        host(panel)
        let turn = Task { await session.submit("go") }
        for _ in 0..<400 where queue.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        try await rest(panel)
        let card = try XCTUnwrap(panel.footer.approval).view
        XCTAssertGreaterThan(card.frame.height, 80)
        XCTAssertLessThanOrEqual(card.convert(card.bounds, to: panel).maxX, panel.bounds.maxX)
        XCTAssertFalse(panel.composer.stopButton.isHidden)
        card.allowButton.performClick(nil)
        await turn.value
        try await rest(panel)
        XCTAssertNil(panel.footer.approval)
        XCTAssertTrue(panel.composer.stopButton.isHidden)
    }

    func testQueueStripReportsActionsAndCollapsesWhenEmpty() {
        let strip = UDAgentQueueStripView()
        var edited: [UUID] = [], removed: [UUID] = [], sent: [UUID] = []
        strip.onEdit = { edited.append($0) }
        strip.onRemove = { removed.append($0) }
        strip.onSendNow = { sent.append($0) }
        XCTAssertEqual(strip.fittingSize.height, 0)
        let items = [UDAgentQueueItem(id: UUID(), text: "第一条"), UDAgentQueueItem(id: UUID(), text: "第二条", sendsAtNextStep: true)]
        strip.items = items
        XCTAssertEqual(strip.fittingSize.height, UDAgentQueueLayout.rowHeight * 2 + 1 + UDAgentQueueLayout.trayInset * 2)
        let buttons = descendants(UDInlineIconButton.self, in: strip)
        XCTAssertEqual(buttons.count, 5, "已标成下一步送达的没有「立即发送」")
        buttons[0].onPress?(); buttons[1].onPress?(); buttons[4].onPress?()
        XCTAssertEqual([sent, edited, removed], [[items[0].id], [items[0].id], [items[1].id]])
    }

    // MARK: 工具栏与历史

    func testToolbarMenusShrinkInsteadOfPushingTheSendButtonOut() {
        let composer = UDAgentComposerView(placeholder: "说点什么")
        let model = UDComposerModelMenuView(state: .init(label: "claude-with-a-very-long-model-name-2026", help: "", groups: [], selection: nil))
        let effort = UDComposerEffortMenuView(options: [UDEffortOption(value: nil, label: "默认"), UDEffortOption(value: "high", label: "高强度思考")], selection: "high")
        composer.toolbarItems = [model, effort]
        composer.canStop = true
        composer.canSend = true
        host(composer, size: NSSize(width: 420, height: 120))
        let wide = model.frame.width
        composer.window?.setContentSize(NSSize(width: 190, height: 120))
        settle(composer)
        XCTAssertEqual(composer.frame.width, 190)
        XCTAssertLessThan(model.frame.width, wide)
        XCTAssertLessThanOrEqual(composer.sendButton.convert(composer.sendButton.bounds, to: composer).maxX, 182.5)
        XCTAssertEqual(composer.sendButton.frame.width, UDAgentComposerLayout.primarySize)
    }

    func testModelPickerFiltersAndPicksWithTheKeyboard() {
        var picked: [String] = [], closed = 0
        let picker = UDModelPickerView(onRefresh: {}, actions: [], onSelect: { picked.append($0.id) }, close: { closed += 1 })
        picker.show(.init(label: "", help: "", groups: [UDModelPickerGroup(id: "a", title: "A", items: [UDModelPickerItem(id: "a/1", groupID: "a", title: "opus"), UDModelPickerItem(id: "a/2", groupID: "a", title: "haiku")])], selection: "a/1"))
        host(picker, size: NSSize(width: 300, height: 200))
        picker.search.text = "hai"
        picker.search.onChange?("hai")
        XCTAssertTrue(picker.coordinator.handleKey(.enter))
        XCTAssertEqual(picked, ["a/2"])
        XCTAssertEqual(closed, 1)
    }

    func testHistoryListLoadsPreviewsSelectsAndDeletes() async throws {
        let schema = Schema([ChatSession.self, ChatMessageRecord.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let store = AgentChatStore(context: ModelContext(container))
        for title in ["第一段", "第二段"] {
            store.startNewChat()
            store.record(.user(title), display: nil, scopeID: nil)
        }
        var selected: [String] = [], deleted: [String] = []
        let list = AgentHistoryListView(store: store, scopeID: nil, newTitle: "新建", emptyTitle: "没有", onSelect: { selected.append($0.title) }, onNew: {}, onDelete: { deleted.append($0.title) })
        host(list, size: NSSize(width: 290, height: 300))
        XCTAssertEqual(list.rows.count, 2)
        XCTAssertEqual(list.rows[0].frame.height, AgentHistoryListView.Row.height)
        XCTAssertTrue(list.rows[0].accessibilityPerformPress())
        XCTAssertEqual(selected.count, 1)
        list.rows[0].onDelete()
        XCTAssertEqual(deleted, selected)
        XCTAssertEqual(list.rows.count, 1)
    }
}
#endif
