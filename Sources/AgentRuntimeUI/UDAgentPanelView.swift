#if os(macOS)
import AgentKit
import AgentRuntime
import AppKit
import SwiftData
import SwiftUI
import UDesignKit

/// 画一段助手文字的视图。流式输出时同一个视图会反复收到越来越长的全文。
@MainActor
public protocol UDAgentMessageRendering: NSView {
    func show(_ markdown: String, isStreaming: Bool)
}

/// 画一条工具调用的视图。状态、结果变了会再收到一次。
@MainActor
public protocol UDAgentToolCardRendering: NSView {
    func show(_ item: AgentToolCallItem)
}

/// 内置助手面板的 AppKit 版，对应 SwiftUI 的 `UDAgentPanel`：消息流、审批卡、排队消息、`/` 菜单和输入区。
/// 一个面板对应一个会话；换会话就换一个面板。标题栏由 app 自己放在上面。
///
/// ```swift
/// let panel = UDAgentPanelView(session: session, approvals: approvals, text: text)
/// panel.makeMessage = { MarkdownBlockView() }
/// panel.toolbarItems = [modelMenu, effortMenu]
/// ```
public final class UDAgentPanelView<Context: Sendable>: NSView {
    /// 助手文字怎么画；缺省只认行内 Markdown。在面板进窗口之前设好。
    public var makeMessage: () -> any UDAgentMessageRendering = { UDAgentPlainMessageView() }
    /// 工具调用怎么画；缺省是一行可展开的轨迹。
    public var makeToolCard: (AgentToolCallItem) -> any UDAgentToolCardRendering = { _ in UDAgentToolTraceView() }
    /// 输入区工具栏左侧的控件。
    public var toolbarItems: [NSView] { get { composer.toolbarItems } set { composer.toolbarItems = newValue } }
    public var slashCommands: SlashCommandMatcher?
    /// 把命令和参数展开成要发的内容。
    public var onSlashCommand: (SlashCommand, String) -> SlashCommandOutcome = { _, _ in .handled }
    /// 空状态的动作钮。
    public var onEmptyAction: () -> Void = {}

    let transcript = UDAgentTranscriptView<AgentPanelRow>(
        insets: NSEdgeInsets(top: AgentTranscriptSpacing.insets.top, left: AgentTranscriptSpacing.insets.leading, bottom: AgentTranscriptSpacing.insets.bottom + 10, right: AgentTranscriptSpacing.insets.trailing))
    let composer: UDAgentComposerView
    let queue = UDAgentQueueStripView()
    let slashMenu = UDSlashMenuView()
    private(set) lazy var footer = AgentFooterView(makeMessage: makeMessage, approvals: approvals)

    private let session: AgentRuntimeSession<Context>
    private let approvals: AgentApprovalQueue
    private let text: UDAgentPanelText
    private var slashSelection = 0
    private var slashDismissed = false
    private var firstRowID: UUID?, lastRowID: UUID?
    private var observations: [UDObservation] = []

    public init(session: AgentRuntimeSession<Context>, approvals: AgentApprovalQueue, text: UDAgentPanelText = UDAgentPanelText()) {
        self.session = session
        self.approvals = approvals
        self.text = text
        composer = UDAgentComposerView(placeholder: text.placeholder)
        super.init(frame: .zero)

        slashMenu.isHidden = true
        let column = NSStackView(views: [transcript, slashMenu, queue, composer])
        column.orientation = .vertical
        column.spacing = 6
        column.detachesHiddenViews = true
        udPin(column, insets: NSEdgeInsets(top: 0, left: 0, bottom: 10, right: 0))
        transcript.setContentHuggingPriority(.init(1), for: .vertical)
        transcript.setContentCompressionResistancePriority(.init(1), for: .vertical)
        NSLayoutConstraint.activate([transcript.widthAnchor.constraint(equalTo: column.widthAnchor)]
            + [slashMenu, queue, composer].map { $0.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -20) })
        queue.isHidden = true
        wire()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public func focusInput() { composer.focus() }

    /// 把文字放进输入框并聚焦（起手提示、外部「问助手」入口）。
    public func seedDraft(_ draft: String) {
        composer.text = draft
        draftChanged()
        composer.focus()
    }

    // MARK: - 接线

    private func wire() {
        transcript.makeRow = { [weak self] in self?.makeRow($0) ?? NSView() }
        transcript.updateRow = { row, view in
            guard case .assistant(let text, let calls) = row.item.kind, let view = view as? AgentReplyRowView else { return false }
            view.show(text: text, calls: calls)
            return true
        }
        transcript.spacingBefore = { $0.isContinued ? AgentTranscriptSpacing.withinGroup : AgentTranscriptSpacing.beforeGroup }
        queue.onSendNow = { [session] in session.sendQueuedAtNextStep(id: $0) }
        queue.onRemove = { [session] in session.removeQueued(id: $0) }
        queue.onEdit = { [weak self] id in
            if let restored = self?.session.takeQueuedForEditing(id: id) { self?.seedDraft(restored) }
        }
        composer.onChange = { [weak self] _ in self?.draftChanged() }
        composer.onSend = { [weak self] in self?.submit(.afterTurn) }
        composer.onSendNow = { [weak self] in self?.submit(.nextStep) }
        composer.onStop = { [session] in session.cancel() }
        composer.onKey = { [weak self] in self?.handleSlashKey($0) ?? false }
        slashMenu.onSelect = { [weak self] item in
            if let command = self?.slashCommands?.command(named: item.trigger) { self?.accept(command) }
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, observations.isEmpty else { return }
        transcript.emptyView = UDAgentEmptyStateView(systemImage: text.emptySystemImage, title: text.emptyTitle, message: text.emptyMessage, capabilities: text.capabilities,
                                                     suggestions: text.suggestions, actionTitle: text.emptyActionTitle,
                                                     onSuggestion: { [weak self] in self?.seedDraft($0) }, onAction: { [weak self] in self?.onEmptyAction() })
        transcript.footerView = footer
        observations = [
            UDObservation(reading: { [session] in session.transcriptItems }, apply: { [weak self] in self?.showItems($0) }),
            UDObservation(reading: { [session, approvals] in (session.streamingText, approvals.pending, session.statusLine) },
                          apply: { [weak self] in self?.footer.show(streaming: $0.0, pending: $0.1, status: $0.2) }),
            UDObservation(reading: { [session] in
                session.queuedMessages.map { UDAgentQueueItem(id: $0.id, text: session.queuedDisplayOverrides[$0.id] ?? $0.text, sendsAtNextStep: $0.delivery == .nextStep) }
            }, apply: { [weak self] items in
                self?.queue.items = items
                self?.queue.isHidden = items.isEmpty
            }),
            UDObservation(reading: { [session] in session.isBusy }, apply: { [weak self] in self?.composer.canStop = $0 }),
        ]
    }

    private func showItems(_ items: [AgentTranscriptItem]) {
        let continued = AgentTranscriptSpacing.continuedToolRows(items)
        // 自己刚发了一条：回到底部看它。
        let sent = items.last.map { if case .user = $0.kind { true } else { false } } ?? false
        let isNew = sent && items.last?.id != lastRowID
        lastRowID = items.last?.id
        transcript.show(items.map { AgentPanelRow(item: $0, isContinued: continued.contains($0.id)) })
        if firstRowID != items.first?.id {
            firstRowID = items.first?.id
            transcript.reset()
        } else if isNew {
            transcript.scrollToBottom()
        }
    }

    private func makeRow(_ row: AgentPanelRow) -> NSView {
        switch row.item.kind {
        case .user(let text): return AgentUserRowView(text)
        case .assistant(let text, let calls):
            let view = AgentReplyRowView(makeMessage: makeMessage, makeToolCard: makeToolCard)
            view.show(text: text, calls: calls)
            return view
        case .orphanToolResult(_, let content, let isError):
            let view = UDAgentToolTraceView()
            view.show(name: String(localized: "结果", bundle: ModuleBundle.bundle, comment: "没有对应工具调用的工具结果的标题"), arguments: "", result: content, status: isError ? .failed : .done)
            return view
        }
    }

    // MARK: - 发送

    private func draftChanged() {
        composer.status = nil
        composer.canSend = !composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if slashCommands?.menuQuery(forDraft: composer.text) == nil { slashDismissed = false }
        slashSelection = 0
        updateSlashMenu()
    }

    private func clearDraft() {
        composer.text = ""
        draftChanged()
    }

    private func submit(_ delivery: AgentQueuedMessage.Delivery) {
        if acceptSelectedSlash() { return }
        let draft = composer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return }
        guard let (command, argument) = slashCommands?.parse(draft) else { return send(draft, display: nil, delivery) }
        switch onSlashCommand(command, argument) {
        case .send(let prompt, let display): send(prompt, display: display, delivery)
        case .handled: clearDraft()
        case .failed(let message): composer.status = message
        }
    }

    private func send(_ prompt: String, display: String?, _ delivery: AgentQueuedMessage.Delivery) {
        // 还没选模型时发不出去：草稿留着，原因由会话的状态行给出。
        if session.canSubmit { clearDraft() }
        Task { [session] in await session.submit(prompt, displayAs: display, delivery: delivery) }
    }

    // MARK: - `/` 菜单

    private var slashMatches: [SlashCommand] {
        let draft = composer.text
        guard !slashDismissed, let slashCommands, !draft.contains("\n"), let query = slashCommands.menuQuery(forDraft: draft) else { return [] }
        return slashCommands.matches(for: query)
    }

    private func updateSlashMenu() {
        let matches = slashMatches
        slashMenu.isHidden = matches.isEmpty
        guard !matches.isEmpty else { return }
        slashSelection = min(slashSelection, matches.count - 1)
        slashMenu.show(matches.map { UDSlashMenuItem(trigger: $0.trigger, title: $0.title, subtitle: $0.subtitle, systemImage: $0.systemImage) },
                       selectedID: matches[slashSelection].trigger)
    }

    private func handleSlashKey(_ key: UDAgentComposerView.Key) -> Bool {
        let count = slashMatches.count
        guard count > 0 else { return false }
        switch key {
        case .up: slashSelection = (slashSelection - 1 + count) % count
        case .down: slashSelection = (slashSelection + 1) % count
        case .tab, .enter: return acceptSelectedSlash()
        case .escape: slashDismissed = true
        }
        updateSlashMenu()
        return true
    }

    private func acceptSelectedSlash() -> Bool {
        let matches = slashMatches
        guard !matches.isEmpty else { return false }
        accept(matches[min(slashSelection, matches.count - 1)])
        return true
    }

    /// 回填命令名，等用户补参数或直接发送。
    private func accept(_ command: SlashCommand) { seedDraft("/\(command.trigger) ") }
}

// MARK: - 行

struct AgentPanelRow: Identifiable, Equatable {
    let item: AgentTranscriptItem
    /// 接着上一行的工具调用，挨紧些。
    let isContinued: Bool
    var id: UUID { item.id }
}

/// 用户说的话：靠右的气泡，左边至少空出一截。
final class AgentUserRowView: NSView {
    init(_ text: String) {
        super.init(frame: .zero)
        let label = UDLabel(text, style: .reading)
        label.isSelectable = true
        // 不开的话，点进去选字会变回系统默认字体。
        label.allowsEditingTextAttributes = true
        let bubble = UDSurfaceView(radius: 11, fill: { UDNSColor.accentTint })
        bubble.udPin(label, insets: NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12))
        bubble.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bubble)
        NSLayoutConstraint.activate([bubble.topAnchor.constraint(equalTo: topAnchor), bubble.bottomAnchor.constraint(equalTo: bottomAnchor), bubble.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     bubble.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 40)])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// 助手的一条：文字，下面是它发起的工具调用。
final class AgentReplyRowView: NSView {
    private let makeMessage: () -> any UDAgentMessageRendering
    private let makeToolCard: (AgentToolCallItem) -> any UDAgentToolCardRendering
    private(set) var message: (any UDAgentMessageRendering)?
    private(set) var cards: [(id: String, item: AgentToolCallItem, view: any UDAgentToolCardRendering)] = []
    private let column = UDColumnView(spacing: UD.Space.sm)
    private let list = UDColumnView(spacing: AgentTranscriptSpacing.withinGroup)

    init(makeMessage: @escaping () -> any UDAgentMessageRendering, makeToolCard: @escaping (AgentToolCallItem) -> any UDAgentToolCardRendering) {
        self.makeMessage = makeMessage
        self.makeToolCard = makeToolCard
        super.init(frame: .zero)
        udPin(column)
        column.addFullWidth(list)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(text: String?, calls: [AgentToolCallItem]) {
        if let text {
            if message == nil {
                let view = makeMessage()
                column.insertArrangedSubview(view, at: 0)
                view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
                message = view
            }
            message?.show(text, isStreaming: false)
        } else {
            message?.removeFromSuperview()
            message = nil
        }
        if cards.map(\.id) != calls.map(\.id) {
            let existing = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            cards = calls.map { call in
                if let card = existing[call.id] { return card }
                let view = makeToolCard(call)
                view.show(call)
                return (call.id, call, view)
            }
            list.replaceAll(cards.map(\.view))
        }
        for (index, call) in calls.enumerated() where cards[index].item != call {
            cards[index].item = call
            cards[index].view.show(call)
        }
        list.isHidden = calls.isEmpty
    }
}

/// 消息流末尾：正在输出的回复、审批卡、状态行。
final class AgentFooterView: NSView {
    private let makeMessage: () -> any UDAgentMessageRendering
    private let approvals: AgentApprovalQueue
    private let column = UDColumnView(spacing: 12)
    private var streaming: (any UDAgentMessageRendering)?
    private(set) var approval: (id: UUID, view: UDAgentApprovalCardView)?
    private var statusView: NSView?
    private var status: AgentStatusLine?
    private lazy var top = column.topAnchor.constraint(equalTo: topAnchor)

    init(makeMessage: @escaping () -> any UDAgentMessageRendering, approvals: AgentApprovalQueue) {
        self.makeMessage = makeMessage
        self.approvals = approvals
        super.init(frame: .zero)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([top, column.leadingAnchor.constraint(equalTo: leadingAnchor), column.trailingAnchor.constraint(equalTo: trailingAnchor), column.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(streaming text: String?, pending: AgentApprovalQueue.Pending?, status: AgentStatusLine?) {
        if let text, !text.isEmpty {
            if streaming == nil {
                let view = makeMessage()
                column.insertArrangedSubview(view, at: 0)
                view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
                streaming = view
            }
            streaming?.show(text, isStreaming: true)
        } else {
            streaming?.removeFromSuperview()
            streaming = nil
        }
        if approval?.id != pending?.id {
            approval?.view.removeFromSuperview()
            approval = pending.map { pending in
                let request = pending.request, id = pending.id, approvals = approvals
                let card = UDAgentApprovalCardView(toolName: request.toolName, reason: request.reason, note: request.policyNote, detail: request.displayText, isDestructive: !request.allowsSessionGrant,
                                                   onDeny: { approvals.decide(.denied, for: id) }, onAllow: { approvals.decide(.granted, for: id) },
                                                   onAllowForSession: request.allowsSessionGrant ? { approvals.decide(.grantedForSession, for: id) } : nil)
                column.addFullWidth(card)
                return (id, card)
            }
        }
        // 等用户点头时不再另外显示状态。
        let status = pending == nil ? status : nil
        if status != self.status {
            self.status = status
            statusView?.removeFromSuperview()
            statusView = status.map(makeStatus)
            statusView.map(column.addFullWidth)
        }
        top.constant = column.arrangedSubviews.isEmpty ? 0 : AgentTranscriptSpacing.beforeGroup
    }

    private func makeStatus(_ status: AgentStatusLine) -> NSView {
        switch status {
        case .busy(let label):
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            let row = NSStackView(views: [spinner, UDLabel(label, style: .note, color: UDNSColor.text3, yieldsWidth: true)])
            row.spacing = 7
            return row
        case .error(let message):
            let label = UDLabel(message, style: .note, color: UDNSColor.danger)
            label.isSelectable = true
            label.allowsEditingTextAttributes = true
            return label
        }
    }
}

// MARK: - 缺省的文字与工具卡

/// 只认行内 Markdown 的助手文字，对应 `UDAgentPlainMessage`。流式输出时只重排最后一段。
public final class UDAgentPlainMessageView: NSView, UDAgentMessageRendering, NSTextViewDelegate {
    private let textView = UDAgentMessageTextView.make()
    private lazy var height = heightAnchor.constraint(equalToConstant: 0)
    private static let top = (UDTextStyle.reading.extraLeading / 2).rounded(.down), bottom = (UDTextStyle.reading.extraLeading / 2).rounded(.up)

    public init() {
        super.init(frame: .zero)
        textView.delegate = self
        addSubview(textView)
        height.isActive = true
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override var isFlipped: Bool { true }

    public func show(_ markdown: String, isStreaming: Bool) {
        textView.show(markdown)
        measure()
    }

    public override func layout() {
        super.layout()
        measure()
    }

    private func measure() {
        guard bounds.width > 0 else { return }
        let content = textView.height(forWidth: bounds.width)
        textView.frame = CGRect(x: 0, y: Self.top, width: bounds.width, height: content)
        if height.constant != content + Self.top + Self.bottom { height.constant = content + Self.top + Self.bottom }
    }
}

extension UDAgentToolTraceView: UDAgentToolCardRendering {
    public func show(_ item: AgentToolCallItem) {
        show(name: item.call.name, arguments: item.call.arguments, result: item.result, resultLength: item.resultLength, status: UDAgentDefaultToolCard.status(item.status))
    }
}

// MARK: - 历史对话

/// 历史对话下拉，对应 `UDAgentHistoryMenu`。列表在展开时现取，不常驻观察数据库。
public final class UDAgentHistoryButton: NSView {
    public var scopeID: UUID?
    public var onSelect: (ChatSession) -> Void = { _ in }
    public var onNew: () -> Void = {}
    public var onDelete: (ChatSession) -> Void = { _ in }

    let button: UDIconButtonView
    private let store: AgentChatStore
    private let newTitle: String, emptyTitle: String
    private lazy var panel = UDDropdownPanel(width: 290, alignment: .trailing, becomesKey: false) { [weak self] panel in
        guard let self else { return NSView() }
        return AgentHistoryListView(store: store, scopeID: scopeID, newTitle: newTitle, emptyTitle: emptyTitle, onSelect: { [weak self] in
            panel.close()
            self?.onSelect($0)
        }, onNew: { [weak self] in
            panel.close()
            self?.onNew()
        }, onDelete: { [weak self] in self?.onDelete($0) })
    }

    public init(store: AgentChatStore, scopeID: UUID?, newTitle: String = String(localized: "新建对话", bundle: ModuleBundle.bundle),
                emptyTitle: String = String(localized: "还没有历史对话", bundle: ModuleBundle.bundle)) {
        self.store = store
        self.scopeID = scopeID
        self.newTitle = newTitle
        self.emptyTitle = emptyTitle
        button = UDIconButtonView(systemImage: "clock.arrow.circlepath", side: 26, accessibilityName: String(localized: "历史对话", bundle: ModuleBundle.bundle))
        super.init(frame: .zero)
        button.toolTip = String(localized: "历史对话", bundle: ModuleBundle.bundle)
        button.onPress = { [weak self] in
            guard let self else { return }
            panel.toggle(from: button)
        }
        udPin(button)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }
}

final class AgentHistoryListView: NSView {
    private(set) var rows: [Row] = []
    private let emptyLabel: UDLabel
    private let scroll = NSScrollView()
    private let list = UDColumnView(spacing: 1)
    private lazy var listHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
    private var loading: Task<Void, Never>?

    init(store: AgentChatStore, scopeID: UUID?, newTitle: String, emptyTitle: String, onSelect: @escaping (ChatSession) -> Void, onNew: @escaping () -> Void,
         onDelete: @escaping (ChatSession) -> Void) {
        emptyLabel = UDLabel(emptyTitle, style: .note, color: UDNSColor.text3)
        super.init(frame: .zero)
        emptyLabel.alignment = .center
        let sessions = store.sessions(scopeID: scopeID, limit: 100)
        rows = sessions.map { session in
            let row = Row(session, isCurrent: session.id == store.currentSession?.id)
            row.onPress = { onSelect(session) }
            row.onDelete = { [weak self, weak row] in
                // 删掉之后不再读这个对话的任何属性。
                if let row { self?.remove(row) }
                onDelete(session)
            }
            return row
        }
        rows.forEach(list.addFullWidth)

        let document = Document()
        document.udPin(list, insets: NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4))
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        let empty = NSView()
        empty.udPin(emptyLabel, insets: NSEdgeInsets(top: 18, left: 12, bottom: 18, right: 12))
        let rule = UDSurfaceView(radius: 0, fill: { UDNSColor.border })
        let footer = NSView()
        footer.udPin(UDPanelActionView(newTitle, systemImage: "plus", onPress: onNew), insets: NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4))
        let column = UDColumnView([empty, scroll, rule, footer], spacing: 0)
        udPin(column)
        listHeight.priority = .init(480)
        NSLayoutConstraint.activate([rule.heightAnchor.constraint(equalToConstant: 1), listHeight, document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                                     document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor)])
        update()
        guard !rows.isEmpty else { return }
        // 第二行的预览在后台取，先留着空位，取到了不跳高。
        loading = Task { [weak self] in
            let previews = await store.previews(for: sessions)
            guard !Task.isCancelled, let self else { return }
            for row in rows { row.preview = previews[row.sessionID] ?? "" }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    isolated deinit { loading?.cancel() }

    private func remove(_ row: Row) {
        row.removeFromSuperview()
        rows.removeAll { $0 === row }
        update()
    }

    private func update() {
        emptyLabel.superview?.isHidden = !rows.isEmpty
        scroll.isHidden = rows.isEmpty
        listHeight.constant = min(CGFloat(rows.count) * (Row.height + 1) + 7, 320)
    }

    private final class Document: NSView { override var isFlipped: Bool { true } }

    /// 一段对话：标题和时间一行，最后说的话一行，行尾是删除。
    final class Row: NSView {
        static let height: CGFloat = 50
        let sessionID: PersistentIdentifier
        var onPress: () -> Void = {}
        var onDelete: () -> Void = {}
        var preview = " " { didSet { previewLabel.text = preview } }

        private let previewLabel = UDLabel(" ", style: .label, color: UDNSColor.text3, lines: 1, yieldsWidth: true)
        private let surface: UDSurfaceView
        private var isHovering = false { didSet { surface.needsDisplay = true } }

        init(_ session: ChatSession, isCurrent: Bool) {
            sessionID = session.persistentModelID
            surface = UDSurfaceView(radius: UD.Radius.sm)
            super.init(frame: .zero)
            surface.fill = { [weak self] in isCurrent ? NSColor(UD.accentSoft) : self?.isHovering == true ? UDNSColor.rowHover : nil }
            let title = session.title.isEmpty ? String(localized: "新对话", bundle: ModuleBundle.bundle, comment: "还没有标题的对话") : session.title
            let time = UFormat.relative(session.updatedAt)
            let timeLabel = UDLabel(time, style: .label, color: UDNSColor.text3, lines: 1)
            timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            let head = NSStackView(views: [UDLabel(title, style: isCurrent ? .emphasis : .body, color: isCurrent ? UDNSColor.text : UDNSColor.text2, lines: 1, yieldsWidth: true), timeLabel])
            head.spacing = 8
            let texts = UDColumnView([head, previewLabel], spacing: 3)
            let remove = UDInlineIconButton("trash", name: String(localized: "删除对话", bundle: ModuleBundle.bundle)) { [weak self] in self?.onDelete() }
            remove.isDimmed = true
            let row = NSStackView(views: [texts, remove])
            row.spacing = 6
            udPin(surface)
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: Self.height), row.centerYAnchor.constraint(equalTo: centerYAnchor),
                                         row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)])
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel("\(title) \(time)")
            setAccessibilitySelected(isCurrent)
            setAccessibilityCustomActions([NSAccessibilityCustomAction(name: String(localized: "删除对话", bundle: ModuleBundle.bundle)) { [weak self] in
                self?.onDelete()
                return self != nil
            }])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func mouseEntered(with event: NSEvent) { isHovering = true }
        override func mouseExited(with event: NSEvent) { isHovering = false }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() }
        }
        override func accessibilityPerformPress() -> Bool {
            onPress()
            return true
        }
    }
}
#endif
