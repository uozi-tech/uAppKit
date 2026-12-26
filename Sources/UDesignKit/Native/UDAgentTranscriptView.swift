#if canImport(AppKit)
import AppKit

/// 对话消息流的 AppKit 版，对应 SwiftUI 的 `UDAgentTranscript`。行的内容由调用方给，这里管排版、滚动和「显示更早」。
///
/// - 打开时只建、只量看得见的几行，其余的空闲时补上；窗口变宽变窄也先排看得见的，长对话不卡。
/// - 停在底部时跟着新内容往下走；往上翻了就停住，正在看的那一行不因为别处变高而跳动。
/// - 行内容用自动布局撑出高度；之后自己变高变矮（展开工具卡、流式输出）会自动重排。
public final class UDAgentTranscriptView<Row: Identifiable & Equatable>: NSView where Row.ID: Sendable {
    /// 建一行。返回的视图跟着这一行走，直到它消失。
    public var makeRow: (Row) -> NSView = { _ in NSView() }
    /// 同一行的内容变了：能就地更新就更新并返回 true；返回 false 会重建这一行。
    public var updateRow: (Row, NSView) -> Bool = { _, _ in false }
    /// 一行和上一行之间的距离。
    public var spacingBefore: (Row) -> CGFloat = { _ in 18 }
    /// 还没有消息时显示的内容。
    public var emptyView: NSView? {
        didSet {
            emptyHost = edgeHost(replacing: emptyHost, emptyView)
            emptyHost?.isHidden = !rows.isEmpty
        }
    }
    /// 最后一行下面的内容（正在输出的回复、审批卡、状态）。
    public var footerView: NSView? { didSet { footerHost = edgeHost(replacing: footerHost, footerView) } }

    /// 正跟着底部走。
    public private(set) var followsTail = true

    private let insets: NSEdgeInsets
    private let windowLimit: Int
    private var limit: Int
    private var rows: [Row] = []
    private(set) var hosts: [Row.ID: UDTranscriptRowHost] = [:]
    private var emptyHost: UDTranscriptRowHost?
    private var footerHost: UDTranscriptRowHost?
    private let earlierHost = UDTranscriptRowHost()
    let earlierButton = UDTranscriptEarlierButton()
    let scroll = NSScrollView()
    private let document = UDTranscriptDocumentView()
    private var isPlacing = false
    private var isLiveScrolling = false
    private var idlePass: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    /// 没量过的行先按这个高度占位。
    private static var estimatedHeight: CGFloat { 60 }
    /// 离底部这么近算停在底部。
    private static var tailTolerance: CGFloat { 24 }

    /// - Parameter windowLimit: 最多同时挂多少行，更早的由顶上的按钮放出来。会话数据不受影响。
    public init(insets: NSEdgeInsets = NSEdgeInsets(top: 16, left: 14, bottom: 10, right: 14), windowLimit: Int = UDTranscriptWindow.defaultLimit) {
        self.insets = insets
        self.windowLimit = max(windowLimit, 1)
        limit = self.windowLimit
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = document
        addSubview(scroll)
        document.place = { [weak self] in self?.place() }
        earlierHost.build = { [earlierButton] in
            let row = NSView()
            earlierButton.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(earlierButton)
            NSLayoutConstraint.activate([earlierButton.centerXAnchor.constraint(equalTo: row.centerXAnchor), earlierButton.topAnchor.constraint(equalTo: row.topAnchor),
                                         earlierButton.bottomAnchor.constraint(equalTo: row.bottomAnchor)])
            return row
        }
        earlierHost.isHidden = true
        document.addSubview(earlierHost)
        earlierButton.onPress = { [weak self] in self?.showEarlier() }

        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        func observe(_ name: Notification.Name, _ object: NSView, _ action: @escaping @MainActor () -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { _ in MainActor.assumeIsolated(action) })
        }
        observe(NSView.boundsDidChangeNotification, clip) { [weak self] in self?.didScroll() }
        observe(NSScrollView.willStartLiveScrollNotification, scroll) { [weak self] in self?.isLiveScrolling = true }
        observe(NSScrollView.didEndLiveScrollNotification, scroll) { [weak self] in
            self?.isLiveScrolling = false
            self?.didScroll()
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        idlePass?.cancel()
    }

    public override var isFlipped: Bool { true }

    // MARK: - 内容

    public func show(_ rows: [Row]) {
        guard rows != self.rows else { return }
        let previous = Dictionary(self.rows.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        self.rows = rows
        for row in rows {
            guard let host = hosts[row.id], let old = previous[row.id], old != row else { continue }
            if let content = host.content, !updateRow(row, content) { host.replaceContent() }
        }
        syncHosts()
    }

    /// 换了一段对话：回到底部，收起放出来的旧消息。
    public func reset() {
        limit = windowLimit
        followsTail = true
        syncHosts()
    }

    public func scrollToBottom() {
        followsTail = true
        document.needsLayout = true
    }

    private var mounted: ArraySlice<Row> { rows[UDTranscriptWindow.startIndex(count: rows.count, limit: limit)...] }

    private func syncHosts() {
        let hidden = rows.count - mounted.count
        earlierHost.isHidden = hidden == 0
        if hidden > 0 { earlierButton.title = String(localized: "显示更早的 \(min(hidden, UDTranscriptWindow.step)) 条", bundle: ModuleBundle.bundle) }
        emptyHost?.isHidden = !rows.isEmpty
        let ids = Set(mounted.map(\.id))
        for (id, host) in hosts where !ids.contains(id) {
            host.removeFromSuperview()
            hosts[id] = nil
        }
        for row in mounted where hosts[row.id] == nil {
            let host = UDTranscriptRowHost()
            let id = row.id
            // 按建的那一刻的内容来：排队等着建的时候，这一行可能又变了。
            host.build = { [weak self] in
                guard let self, let row = self.rows.last(where: { $0.id == id }) else { return NSView() }
                return makeRow(row)
            }
            hosts[id] = host
            document.addSubview(host)
        }
        document.needsLayout = true
    }

    private func edgeHost(replacing old: UDTranscriptRowHost?, _ view: NSView?) -> UDTranscriptRowHost? {
        old?.removeFromSuperview()
        document.needsLayout = true
        guard let view else { return nil }
        let host = UDTranscriptRowHost()
        host.build = { view }
        document.addSubview(host)
        return host
    }

    private func showEarlier() {
        // 停在现在看着的位置，旧消息长在上面。
        followsTail = false
        limit = UDTranscriptWindow.expanded(limit, count: rows.count)
        syncHosts()
    }

    // MARK: - 排版

    public override func layout() {
        super.layout()
        guard scroll.frame != bounds else { return }
        scroll.frame = bounds
        document.needsLayout = true
    }

    private struct Slot {
        let host: UDTranscriptRowHost
        let gap: CGFloat
        var y: CGFloat = 0
        var height: CGFloat
        var maxY: CGFloat { y + height }
    }

    private func slots() -> [Slot] {
        func slot(_ host: UDTranscriptRowHost, gap: CGFloat) -> Slot { Slot(host: host, gap: gap, height: host.height ?? Self.estimatedHeight) }
        var slots: [Slot] = []
        if rows.isEmpty {
            if let emptyHost { slots.append(slot(emptyHost, gap: 0)) }
        } else {
            if !earlierHost.isHidden { slots.append(slot(earlierHost, gap: 0)) }
            for row in mounted { if let host = hosts[row.id] { slots.append(slot(host, gap: spacingBefore(row))) } }
        }
        if let footerHost { slots.append(slot(footerHost, gap: 0)) }
        return slots
    }

    /// 摆好每一行。先量看得见的，剩下的留给空闲时；视口锁在底部或正在看的那一行上。
    private func place() {
        let size = scroll.contentSize, width = max(size.width - insets.left - insets.right, 0)
        guard width > 0, size.height > 0, !isPlacing else { return }
        isPlacing = true
        defer { isPlacing = false }
        var slots = slots()
        let clip = scroll.contentView, offset = clip.bounds.minY
        // 正在看的那一行，和它露出来的位置。
        let anchor = followsTail ? nil : slots.first { $0.host !== earlierHost && $0.host.isPlaced && $0.host.frame.maxY > offset }?.host
        let anchorOffset = anchor.map { $0.frame.minY - offset } ?? 0

        var target = offset
        func arrange() {
            var y = insets.top
            for index in slots.indices {
                y += slots[index].gap
                slots[index].y = y
                y += slots[index].height
            }
            let limit = max(y + insets.bottom - size.height, 0)
            if followsTail {
                target = limit
            } else if let anchor, let slot = slots.first(where: { $0.host === anchor }) {
                target = min(max(slot.y - anchorOffset, 0), limit)
            } else {
                target = min(offset, limit)
            }
        }
        arrange()
        // 量完一轮位置会变，可能又露出没量过的，直到看得见的都量过。
        for _ in 0..<20 {
            var changed = false
            for index in slots.indices where slots[index].host.measuredWidth != width && slots[index].maxY >= target - 200 && slots[index].y <= target + size.height + 200 {
                slots[index].height = slots[index].host.measure(width: width)
                changed = true
            }
            guard changed else { break }
            arrange()
        }
        for slot in slots {
            slot.host.frame = CGRect(x: insets.left, y: slot.y, width: slot.host.measuredWidth ?? width, height: slot.height)
            slot.host.isPlaced = true
        }
        document.setFrameSize(NSSize(width: size.width, height: max((slots.last?.maxY ?? 0) + insets.bottom, size.height)))
        if abs(clip.bounds.minY - target) > 0.5, !(isLiveScrolling && followsTail) {
            clip.scroll(to: NSPoint(x: 0, y: target))
            scroll.reflectScrolledClipView(clip)
        }
        scheduleIdlePass(width: width)
    }

    /// 空闲时把没量过的行补上，一次几毫秒，从下往上。
    private func scheduleIdlePass(width: CGFloat) {
        guard idlePass == nil, slots().contains(where: { $0.host.measuredWidth != width }) else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.measureRemaining() } }
        idlePass = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: work)
    }

    private func measureRemaining() {
        idlePass = nil
        let deadline = CACurrentMediaTime() + 0.006
        let width = max(scroll.contentSize.width - insets.left - insets.right, 0)
        guard width > 0 else { return }
        isPlacing = true
        for slot in slots().reversed() where slot.host.measuredWidth != width {
            _ = slot.host.measure(width: width)
            if CACurrentMediaTime() > deadline { break }
        }
        isPlacing = false
        document.needsLayout = true
    }

    private func didScroll() {
        guard !isPlacing else { return }
        let distance = document.frame.height - scroll.contentView.bounds.maxY
        followsTail = distance <= Self.tailTolerance
        let visible = scroll.contentView.bounds, width = max(scroll.contentSize.width - insets.left - insets.right, 0)
        if slots().contains(where: { $0.host.measuredWidth != width && $0.host.frame.maxY >= visible.minY && $0.host.frame.minY <= visible.maxY }) { document.needsLayout = true }
    }
}

/// 一行的容器：要用到时才建内容，记着上次量的高度。
final class UDTranscriptRowHost: NSView {
    var build: () -> NSView = { NSView() }
    private(set) var content: NSView?
    private(set) var height: CGFloat?
    private(set) var measuredWidth: CGFloat?
    var isPlaced = false
    private var isMeasuring = false

    override var isFlipped: Bool { true }

    func replaceContent() {
        content?.removeFromSuperview()
        content = nil
        measuredWidth = nil
        superview?.needsLayout = true
    }

    func measure(width: CGFloat) -> CGFloat {
        isMeasuring = true
        defer { isMeasuring = false }
        if content == nil {
            let view = build()
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor), view.topAnchor.constraint(equalTo: topAnchor)])
            content = view
        }
        setFrameSize(NSSize(width: width, height: frame.height))
        measuredWidth = width
        // 折行的文字按宽度定高：第一遍得到宽度，第二遍才得到高度。
        var last: CGFloat = -1
        for _ in 0..<4 {
            layoutSubtreeIfNeeded()
            let current = content?.frame.height ?? 0
            if current == last { break }
            last = current
        }
        height = last
        return last
    }

    override func layout() {
        super.layout()
        guard !isMeasuring, let content, measuredWidth != nil, abs(content.frame.height - (height ?? 0)) > 0.5 else { return }
        height = content.frame.height
        superview?.needsLayout = true
    }
}

private final class UDTranscriptDocumentView: NSView {
    var place: (() -> Void)?
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        place?()
    }
}

/// 「显示更早的 N 条」。
final class UDTranscriptEarlierButton: UDNativeButton {
    override var title: String { didSet { if title != oldValue { contentChanged() } } }
    private static let font = UDTextStyle.label.nsFont

    init() { super.init() }

    override var contentSize: CGSize { CGSize(width: UDPanelNativeStyle.textWidth(title, font: Self.font) + 36, height: 26) }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: bounds.height / 2) }

    override func drawContent() {
        UDNativeDrawing.fill(shapePath, showsHover ? UDNSColor.panelHover : NSColor(UD.fillSoft))
        let color = showsHover ? UDNSColor.text2 : UDNSColor.text3
        UDNativeDrawing.symbol("chevron.up", size: 9, weight: .semibold, color: color, center: CGPoint(x: leadingX(10, width: 10) + 5, y: bounds.midY))
        let width = max(bounds.width - 36, 0)
        UDPanelNativeStyle.drawSingleLine(title, font: Self.font, color: color, x: leadingX(26, width: width), width: width, centerY: bounds.midY)
    }
}
#endif
