import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Agent 消息流的**渲染窗口**（uTerm `AgentMessageWindow` 收编）。
///
/// 会话数据一条都不裁：受限的只有「同时挂进 SwiftUI 视图树的行数」，超出窗口的旧行由顶部的
/// 「显示更早的 N 条」按需放开。依据：消息流是 `LazyVStack`，但每行里包着非 lazy 的 Markdown，
/// 懒栈只能推迟行的构造、推不掉行的几何维护，挂载与文档高度随会话总长线性增长
/// （uTerm `docs/scroll-perf-findings.md`、uTable `docs/perf-findings-agent-panel.md`，两边都定在 200 条）。
public enum UDTranscriptWindow {
    /// 默认挂载上限。
    public nonisolated static let defaultLimit = 200
    /// 点一次「显示更早」放开多少条。
    public nonisolated static let step = 200

    /// 要挂载的首条下标。`limit <= 0` 或 `limit >= count` 表示不裁。
    public nonisolated static func startIndex(count: Int, limit: Int) -> Int {
        guard count > 0, limit > 0, limit < count else { return 0 }
        return count - limit
    }

    /// 被折叠掉的旧行数（= `startIndex`）。
    public nonisolated static func hiddenCount(count: Int, limit: Int) -> Int {
        startIndex(count: count, limit: limit)
    }

    /// 点一次「显示更早」之后的新上限；不会超过总条数，也不会溢出。剩下不足一步就直接放开全部。
    public nonisolated static func expanded(_ limit: Int, count: Int) -> Int {
        guard limit > 0, limit < count else { return count }
        guard count - limit > step else { return count }
        return limit + step
    }
}

/// 贴底滚动策略（uTerm `AgentScrollPolicy` 收编）。流式文本与 Markdown 排版都按批次刷新，
/// 自动贴底也必须合并，否则每个 SSE 碎片都会启动一次 `LazyVStack` 布局事务。
public enum UDTranscriptScrollPolicy {
    public nonisolated static let coalescingDelay: Double = 0.10
    public nonisolated static let bottomTolerance: CGFloat = 96

    public nonisolated static func isNearBottom(visibleMaxY: CGFloat, contentHeight: CGFloat,
                                                tolerance: CGFloat = bottomTolerance) -> Bool {
        guard visibleMaxY.isFinite, contentHeight.isFinite else { return false }
        return visibleMaxY >= max(0, contentHeight - tolerance)
    }

    /// 贴底跟随要盯的布局量：可滚高度（内容高 − 视口高），以及视口此刻是否在底部容差带里。
    /// 只在这两者变化时才回调，滚动途中的每一帧偏移不会触发。
    public struct TailGeometry: Equatable, Sendable {
        public var scrollableHeight: CGFloat
        public var isNearBottom: Bool

        public init(contentHeight: CGFloat, containerHeight: CGFloat, visibleMaxY: CGFloat) {
            scrollableHeight = contentHeight.isFinite && containerHeight.isFinite
                ? max(0, contentHeight - containerHeight) : 0
            isNearBottom = UDTranscriptScrollPolicy.isNearBottom(visibleMaxY: visibleMaxY,
                                                                 contentHeight: contentHeight)
        }
    }

    /// 原本在底部、而可滚高度变大 = 底边被挤出了视口，跟随中就得补滚一次。
    ///
    /// 只听消息模型不够：流式 Markdown 重排、工具卡展开、排队条带把视口挤矮，最终都只体现在
    /// 可滚高度上。「原本在底部」防的是没有手势相位的滚动（拖滚动条、程序滚动）：懒栈在新位置
    /// 重估行高也会改可滚高度，不加这条就会把人拽回底部。
    public nonisolated static func needsRepin(from old: TailGeometry, to new: TailGeometry) -> Bool {
        old.isNearBottom && new.scrollableHeight > old.scrollableHeight + 0.5
    }
}

/// 贴底滚动的合并器：一个合并窗口里只发一次滚动。视图用 `@State` 持有。
@MainActor
public final class UDTailScrollCoalescer {
    private let delay: Double
    private var pending: DispatchWorkItem?

    public init(delay: Double = UDTranscriptScrollPolicy.coalescingDelay) {
        self.delay = delay
    }

    /// 窗口里已有一次排着就不再排（合并）；否则 `delay` 之后执行。
    public func schedule(_ action: @escaping @MainActor () -> Void) {
        guard pending == nil else { return }
        arm(action)
    }

    /// 取消在排的那次，从现在重新计时（去抖）。
    public func restart(_ action: @escaping @MainActor () -> Void) {
        cancel()
        arm(action)
    }

    public func cancel() {
        pending?.cancel()
        pending = nil
    }

    public var isPending: Bool { pending != nil }

    private func arm(_ action: @escaping @MainActor () -> Void) {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pending = nil
                action()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

/// Agent 消息流：`LazyVStack` + 渲染窗口 + 原生滚动容器合并贴底。
///
/// 保持 SwiftUI 视图树承载行内容（完整保留调用方注入的任意 `@Environment` 键与 `@Observable` 对象、
/// `.textSelection`、动态流式行高与展开态），同时把「几何观测与贴底滚动」下沉到底层
/// `NSScrollView`（macOS）/ `UIScrollView`（iOS）：
/// - 去掉 `ScrollViewReader` + `proxy.scrollTo(_, anchor: .bottom)`：不再在每次贴底时触发
///   `LazyVStack` 的全量估高（`measureEstimates`），改为 O(1) 直接写 `NSClipView` 原点 / `contentOffset`；
/// - 跟随状态放在非响应式的 `UDTranscriptScrollController` 里：用户滚动起停不再让 `UDAgentTranscript.body`
///   重算与 diff 整份行列表；
/// - 每行外包 `TranscriptAlignmentBarrier`，截断 `LazyVStack(alignment: .leading)` 往 Markdown 子树递归
///   查询显式对齐参考线的重排开销。
///
/// 纯展示组件：行的类型与内容全由调用方给。
/// - `resetToken`：换会话时变（通常传首行 id），渲染窗口收回默认值。
public struct UDAgentTranscript<Row: Identifiable, RowContent: View, Footer: View, Empty: View>: View {
    let rows: [Row]
    let windowLimit: Int
    let spacing: CGFloat
    let insets: EdgeInsets
    let resetToken: AnyHashable?
    let earlierLabel: (Int) -> String
    @ViewBuilder let row: (Row) -> RowContent
    @ViewBuilder let footer: () -> Footer
    @ViewBuilder let empty: () -> Empty

    @State private var expandedLimit: Int?
    @State private var scrollController = UDTranscriptScrollController()

    public init(
        rows: [Row],
        windowLimit: Int = UDTranscriptWindow.defaultLimit,
        spacing: CGFloat = 18,
        insets: EdgeInsets = EdgeInsets(top: 16, leading: 14, bottom: 0, trailing: 14),
        resetToken: AnyHashable? = nil,
        earlierLabel: @escaping (Int) -> String = { String(localized: "显示更早的 \($0) 条", bundle: ModuleBundle.bundle) },
        @ViewBuilder row: @escaping (Row) -> RowContent,
        @ViewBuilder footer: @escaping () -> Footer,
        @ViewBuilder empty: @escaping () -> Empty
    ) {
        self.rows = rows
        self.windowLimit = windowLimit
        self.spacing = spacing
        self.insets = insets
        self.resetToken = resetToken
        self.earlierLabel = earlierLabel
        self.row = row
        self.footer = footer
        self.empty = empty
    }

    private var effectiveLimit: Int { max(expandedLimit ?? windowLimit, 1) }

    private var mountedRows: ArraySlice<Row> {
        rows[UDTranscriptWindow.startIndex(count: rows.count, limit: effectiveLimit)...]
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: spacing) {
                if rows.isEmpty {
                    empty()
                } else {
                    earlierButton
                    ForEach(mountedRows) { item in
                        TranscriptAlignmentBarrier {
                            row(item)
                        }
                    }
                }
                footer()
                // 底部留白（10pt）：贴底滚动对齐到文档底边时与输入区保持一致呼吸感。
                Color.clear.frame(height: 10)
            }
            .padding(insets)
            .background(alignment: .topLeading) {
                UDTranscriptScrollProbe(controller: scrollController)
                    .frame(width: 0, height: 0)
            }
        }
        .defaultScrollAnchor(.bottom)
        .modifier(TranscriptTailFollowModifier(controller: scrollController))
        .onChange(of: resetToken) { _, _ in
            expandedLimit = nil
            scrollController.resetForConversationChange()
        }
        .onDisappear { scrollController.cancelPending() }
    }

    @ViewBuilder
    private var earlierButton: some View {
        let hidden = UDTranscriptWindow.hiddenCount(count: rows.count, limit: effectiveLimit)
        if hidden > 0 {
            HStack {
                Spacer(minLength: 0)
                Button {
                    scrollController.disengageForEarlierExpansion()
                    expandedLimit = UDTranscriptWindow.expanded(effectiveLimit, count: rows.count)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.up").font(.system(size: 9, weight: .semibold))
                        Text(earlierLabel(min(hidden, UDTranscriptWindow.step))).udTextStyle(.label)
                    }
                    .foregroundStyle(UD.text3)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background { Capsule().fill(UD.fillSoft) }
                    .contentShape(Capsule())
                }
                .buttonStyle(.udPlain)
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - 行对齐屏障

/// 原样摆放行内容，但不向外报告显式对齐参考线（同 uTerm `AlignmentBarrier`）。
///
/// `LazyVStack(alignment: .leading)` 问行要 `.leading` 参考线时会递归量整棵 Markdown；
/// 行本身铺满宽度、左起对齐，不需要把内部参考线暴露给外层栈。若调用方的 `@ViewBuilder row`
/// 返回多个兄弟视图，安全退化为垂直零间距堆叠，不丢子视图。
private struct TranscriptAlignmentBarrier: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        if subviews.count == 1 {
            return subviews[0].sizeThatFits(proposal)
        }
        var maxWidth: CGFloat = 0
        var totalHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(proposal)
            maxWidth = max(maxWidth, size.width)
            totalHeight += size.height
        }
        return CGSize(width: maxWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        if subviews.count == 1 {
            // 原样转交量尺寸时的提议，避免子视图尺寸缓存失配导致整棵 Markdown 重排。
            subviews[0].place(at: bounds.origin, proposal: proposal)
            return
        }
        var y = bounds.minY
        for subview in subviews {
            let size = subview.sizeThatFits(proposal)
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: proposal)
            y += size.height
        }
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }
}

// MARK: - 原生滚动几何与状态机

/// 从底层 `NSScrollView` / `UIScrollView` 采样出的一拍滚动几何（统一折算到自上而下坐标系）。
struct UDTranscriptScrollSnapshot: Equatable, Sendable {
    var contentHeight: CGFloat
    var containerHeight: CGFloat
    var visibleMaxY: CGFloat
    /// 平台原生滚动偏移 Y（用于判别 clip 偏移是否真的动了，避免尺寸变更伴随的空通知误判为用户滚动）。
    var clipOriginY: CGFloat

    var tailGeometry: UDTranscriptScrollPolicy.TailGeometry {
        UDTranscriptScrollPolicy.TailGeometry(
            contentHeight: contentHeight,
            containerHeight: containerHeight,
            visibleMaxY: visibleMaxY)
    }
}

/// AppKit / UIKit 滚动坐标换算（纯函数，单测直接覆 `isFlipped` 正反两种文档坐标系与 insets）。
enum UDTranscriptNativeScrollMath {
    /// 把 AppKit `NSScrollView` 的文档高、可见区与内边距折算为统一的自上而下 `UDTranscriptScrollSnapshot`。
    nonisolated static func macOSSnapshot(
        documentHeight: CGFloat,
        visibleRect: CGRect,
        topInset: CGFloat,
        bottomInset: CGFloat,
        isFlipped: Bool,
        clipOriginY: CGFloat
    ) -> UDTranscriptScrollSnapshot {
        let docHeight = documentHeight.isFinite ? max(0, documentHeight) : 0
        let containerHeight = visibleRect.height.isFinite
            ? max(0, visibleRect.height - topInset - bottomInset) : 0
        let visibleMaxY: CGFloat
        if isFlipped {
            visibleMaxY = visibleRect.maxY - bottomInset
        } else {
            if docHeight <= containerHeight {
                visibleMaxY = containerHeight
            } else {
                let distanceToBottom = max(0, visibleRect.minY + bottomInset)
                visibleMaxY = docHeight - distanceToBottom
            }
        }
        return UDTranscriptScrollSnapshot(
            contentHeight: docHeight,
            containerHeight: containerHeight,
            visibleMaxY: visibleMaxY,
            clipOriginY: clipOriginY)
    }

    /// AppKit 贴底目标 `clipView.bounds.origin.y`（调用方再经 `constrainBoundsRect` 夹紧）。
    nonisolated static func macOSTargetBottomOriginY(
        documentHeight: CGFloat,
        clipHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat,
        isFlipped: Bool
    ) -> CGFloat {
        guard documentHeight.isFinite, clipHeight.isFinite else { return 0 }
        if isFlipped {
            return max(-topInset, documentHeight + bottomInset - clipHeight)
        } else {
            return -bottomInset
        }
    }

    /// UIKit 贴底目标 `scrollView.contentOffset.y`。
    nonisolated static func iOSTargetBottomOffsetY(
        contentHeight: CGFloat,
        containerHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat
    ) -> CGFloat {
        guard contentHeight.isFinite, containerHeight.isFinite else { return -topInset }
        return max(-topInset, contentHeight - containerHeight + bottomInset)
    }
}

/// 非响应式的贴底控制器（`@State` 持有引用；属性变更不触发 `UDAgentTranscript.body` 重算）。
@MainActor
final class UDTranscriptScrollController {
    private(set) var followsTail = true
    private let coalescer: UDTailScrollCoalescer
    private var lastGeometry: UDTranscriptScrollPolicy.TailGeometry?
    private var lastContentHeight: CGFloat?
    private var lastContainerHeight: CGFloat?
    private var lastClipOriginY: CGFloat?
    private var isLiveScrolling = false
    private var isProgrammaticScroll = false
    private var pendingPinOnAttach = false

    /// 底层滚动容器提供的直接贴底动作：返回 `true` 表示容器已附着并完成（或已在底）。
    var scrollToBottomAction: (() -> Bool)?
    /// 读取贴底后最新几何，用来刷新基准线。
    var currentSnapshotProvider: (() -> UDTranscriptScrollSnapshot?)?

    init(delay: Double = UDTranscriptScrollPolicy.coalescingDelay) {
        self.coalescer = UDTailScrollCoalescer(delay: delay)
    }

    var isRepinPending: Bool { coalescer.isPending }

    func cancelPending() {
        coalescer.cancel()
        pendingPinOnAttach = false
    }

    func resetForConversationChange() {
        coalescer.cancel()
        followsTail = true
        lastGeometry = nil
        lastContentHeight = nil
        lastContainerHeight = nil
        lastClipOriginY = nil
        isLiveScrolling = false
        pendingPinOnAttach = false
        scheduleRepin()
    }

    func handleAttached(snapshot: UDTranscriptScrollSnapshot?) {
        if let snapshot {
            recordBaseline(snapshot)
        }
        if pendingPinOnAttach, followsTail {
            pendingPinOnAttach = false
            performPinIfFollowing()
        }
    }

    func handleDetached() {
        coalescer.cancel()
        isLiveScrolling = false
    }

    func handleWillStartLiveScroll() {
        isLiveScrolling = true
        followsTail = false
        coalescer.cancel()
        pendingPinOnAttach = false
    }

    func handleDidEndLiveScroll(snapshot: UDTranscriptScrollSnapshot) {
        isLiveScrolling = false
        let geo = snapshot.tailGeometry
        followsTail = geo.isNearBottom
        recordBaseline(snapshot)
    }

    /// iOS 18+ `.onScrollPhaseChange(.idle)` 入口。
    func handleScrollIdle(visibleMaxY: CGFloat, contentHeight: CGFloat) {
        isLiveScrolling = false
        followsTail = UDTranscriptScrollPolicy.isNearBottom(
            visibleMaxY: visibleMaxY, contentHeight: contentHeight)
    }

    /// iOS 18+ `.onScrollGeometryChange` 入口。
    func handleSwiftUIGeometryChange(
        from old: UDTranscriptScrollPolicy.TailGeometry,
        to new: UDTranscriptScrollPolicy.TailGeometry
    ) {
        if UDTranscriptScrollPolicy.needsRepin(from: old, to: new) {
            scheduleRepin()
        }
    }

    /// AppKit `clipView` `boundsDidChange` 入口：区分「纯用户滚轮 / 拖滚动条」与「布局增高伴随的空通知」。
    func handleBoundsDidChange(snapshot: UDTranscriptScrollSnapshot) {
        guard !isProgrammaticScroll else { return }
        let newGeo = snapshot.tailGeometry
        if isLiveScrolling {
            recordBaseline(snapshot)
            return
        }
        let sizesStable = lastContentHeight.map { abs($0 - snapshot.contentHeight) <= 0.5 } ?? false
            && lastContainerHeight.map { abs($0 - snapshot.containerHeight) <= 0.5 } ?? false
        let originMoved = lastClipOriginY.map { abs($0 - snapshot.clipOriginY) > 0.5 } ?? false

        if originMoved {
            followsTail = newGeo.isNearBottom
            if !followsTail {
                coalescer.cancel()
                pendingPinOnAttach = false
            }
        } else if !sizesStable, let oldGeo = lastGeometry,
                  UDTranscriptScrollPolicy.needsRepin(from: oldGeo, to: newGeo) {
            scheduleRepin()
        }
        recordBaseline(snapshot)
    }

    /// 用户点击「显示更早」展开顶部历史行前主动退出贴底，防止内容增高后被补滚拽回底部。
    func disengageForEarlierExpansion() {
        followsTail = false
        coalescer.cancel()
        pendingPinOnAttach = false
    }

    /// AppKit `documentView` / `clipView` `frameDidChange` 入口：内容增高或视口变矮时合并补滚。
    func handleGeometryDidChange(snapshot: UDTranscriptScrollSnapshot) {
        guard !isProgrammaticScroll else { return }
        let newGeo = snapshot.tailGeometry
        if !isLiveScrolling, let oldGeo = lastGeometry,
           UDTranscriptScrollPolicy.needsRepin(from: oldGeo, to: newGeo) {
            scheduleRepin()
        }
        recordBaseline(snapshot)
    }

    func scheduleRepin() {
        guard followsTail else { return }
        coalescer.schedule { [weak self] in
            self?.performPinIfFollowing()
        }
    }

    func performPinIfFollowing() {
        guard followsTail else { return }
        guard let action = scrollToBottomAction else {
            pendingPinOnAttach = true
            return
        }
        isProgrammaticScroll = true
        let didScroll = action()
        isProgrammaticScroll = false
        if !didScroll {
            pendingPinOnAttach = true
            return
        }
        pendingPinOnAttach = false
        if let postPin = currentSnapshotProvider?() {
            recordBaseline(postPin)
        }
    }

    private func recordBaseline(_ snapshot: UDTranscriptScrollSnapshot) {
        lastGeometry = snapshot.tailGeometry
        lastContentHeight = snapshot.contentHeight
        lastContainerHeight = snapshot.containerHeight
        lastClipOriginY = snapshot.clipOriginY
    }
}

// MARK: - 平台修饰符与原生滚动探针

private struct TranscriptTailFollowModifier: ViewModifier {
    let controller: UDTranscriptScrollController

    func body(content: Content) -> some View {
        #if os(macOS)
        if #available(macOS 15, *) {
            // `.bottom` 会把短于视口的内容贴到底部、顶上留一大块空白；只覆盖短内容的对齐角色。
            content.defaultScrollAnchor(.top, for: .alignment)
        } else {
            content
        }
        #else
        content
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollPhaseChange { _, phase, context in
                if phase == .tracking || phase == .interacting {
                    controller.handleWillStartLiveScroll()
                }
                if phase == .idle {
                    controller.handleScrollIdle(
                        visibleMaxY: context.geometry.visibleRect.maxY,
                        contentHeight: context.geometry.contentSize.height)
                }
            }
            .onScrollGeometryChange(for: UDTranscriptScrollPolicy.TailGeometry.self) { geometry in
                UDTranscriptScrollPolicy.TailGeometry(
                    contentHeight: geometry.contentSize.height,
                    containerHeight: geometry.containerSize.height,
                    visibleMaxY: geometry.visibleRect.maxY)
            } action: { old, new in
                controller.handleSwiftUIGeometryChange(from: old, to: new)
            }
        #endif
    }
}

#if os(macOS)
private struct UDTranscriptScrollProbe: NSViewRepresentable {
    let controller: UDTranscriptScrollController

    func makeNSView(context: Context) -> TranscriptScrollProbeView {
        let view = TranscriptScrollProbeView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: TranscriptScrollProbeView, context: Context) {
        nsView.controller = controller
        nsView.ensureAttached()
    }

    static func dismantleNSView(_ nsView: TranscriptScrollProbeView, coordinator: ()) {
        nsView.detach()
    }
}

/// 装在 `ScrollView` 内容里的 0×0 透明视图：找到外层 `NSScrollView`，接管几何通知与 O(1) 贴底滚动。
private final class TranscriptScrollProbeView: NSView {
    weak var controller: UDTranscriptScrollController? {
        didSet { bindControllerActions() }
    }

    private weak var observedScrollView: NSScrollView?
    private weak var observedClipView: NSClipView?
    private weak var observedDocumentView: NSView?
    private var didRetryAttach = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            detach()
        } else {
            attach()
        }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview != nil, window != nil { attach() }
    }

    func ensureAttached() {
        guard window != nil else { return }
        if observedScrollView == nil {
            attach()
        } else {
            syncDocumentObserver()
            bindControllerActions()
        }
    }

    func attach() {
        guard let scroll = enclosingScrollView else {
            guard !didRetryAttach else { return }
            didRetryAttach = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.didRetryAttach = false
                guard self.window != nil else { return }
                self.attach()
            }
            return
        }
        guard scroll !== observedScrollView else {
            syncDocumentObserver()
            bindControllerActions()
            return
        }
        detach()
        observedScrollView = scroll
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        observedClipView = clip

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(willStartLiveScroll(_:)),
                           name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        center.addObserver(self, selector: #selector(didEndLiveScroll(_:)),
                           name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        center.addObserver(self, selector: #selector(clipBoundsDidChange(_:)),
                           name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(geometryDidChange(_:)),
                           name: NSView.frameDidChangeNotification, object: clip)
        syncDocumentObserver()
        bindControllerActions()
        controller?.handleAttached(snapshot: currentSnapshot())
    }

    func detach() {
        didRetryAttach = false
        guard observedScrollView != nil || observedClipView != nil || observedDocumentView != nil else { return }
        NotificationCenter.default.removeObserver(self)
        observedScrollView = nil
        observedClipView = nil
        observedDocumentView = nil
        controller?.scrollToBottomAction = nil
        controller?.currentSnapshotProvider = nil
        controller?.handleDetached()
    }

    private func syncDocumentObserver() {
        guard let scroll = observedScrollView else { return }
        let doc = scroll.documentView
        guard doc !== observedDocumentView else { return }
        let center = NotificationCenter.default
        if let oldDoc = observedDocumentView {
            center.removeObserver(self, name: NSView.frameDidChangeNotification, object: oldDoc)
        }
        observedDocumentView = doc
        if let doc {
            doc.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(geometryDidChange(_:)),
                               name: NSView.frameDidChangeNotification, object: doc)
        }
    }

    private func bindControllerActions() {
        guard let controller else { return }
        controller.scrollToBottomAction = { [weak self] in
            self?.scrollToBottom() ?? false
        }
        controller.currentSnapshotProvider = { [weak self] in
            self?.currentSnapshot()
        }
    }

    private func currentSnapshot() -> UDTranscriptScrollSnapshot? {
        guard let scroll = observedScrollView, let doc = scroll.documentView else { return nil }
        let clip = scroll.contentView
        let insets = clip.contentInsets
        return UDTranscriptNativeScrollMath.macOSSnapshot(
            documentHeight: doc.frame.height,
            visibleRect: clip.documentVisibleRect,
            topInset: insets.top,
            bottomInset: insets.bottom,
            isFlipped: doc.isFlipped,
            clipOriginY: clip.bounds.origin.y)
    }

    private func scrollToBottom() -> Bool {
        guard let scroll = observedScrollView, let doc = scroll.documentView else { return false }
        let clip = scroll.contentView
        let insets = clip.contentInsets
        let rawY = UDTranscriptNativeScrollMath.macOSTargetBottomOriginY(
            documentHeight: doc.frame.height,
            clipHeight: clip.bounds.height,
            topInset: insets.top,
            bottomInset: insets.bottom,
            isFlipped: doc.isFlipped)
        let constrained = clip.constrainBoundsRect(
            NSRect(origin: NSPoint(x: clip.bounds.origin.x, y: rawY), size: clip.bounds.size))
        guard abs(clip.bounds.origin.y - constrained.origin.y) > 0.5 else { return true }
        clip.scroll(to: constrained.origin)
        scroll.reflectScrolledClipView(clip)
        return true
    }

    @objc private func willStartLiveScroll(_ note: Notification) {
        controller?.handleWillStartLiveScroll()
    }

    @objc private func didEndLiveScroll(_ note: Notification) {
        syncDocumentObserver()
        if let snapshot = currentSnapshot() {
            controller?.handleDidEndLiveScroll(snapshot: snapshot)
        }
    }

    @objc private func clipBoundsDidChange(_ note: Notification) {
        syncDocumentObserver()
        if let snapshot = currentSnapshot() {
            controller?.handleBoundsDidChange(snapshot: snapshot)
        }
    }

    @objc private func geometryDidChange(_ note: Notification) {
        syncDocumentObserver()
        if let snapshot = currentSnapshot() {
            controller?.handleGeometryDidChange(snapshot: snapshot)
        }
    }
}
#elseif canImport(UIKit)
private struct UDTranscriptScrollProbe: UIViewRepresentable {
    let controller: UDTranscriptScrollController

    func makeUIView(context: Context) -> TranscriptScrollProbeView {
        let view = TranscriptScrollProbeView()
        view.controller = controller
        return view
    }

    func updateUIView(_ uiView: TranscriptScrollProbeView, context: Context) {
        uiView.controller = controller
        uiView.ensureAttached()
    }

    static func dismantleUIView(_ uiView: TranscriptScrollProbeView, coordinator: ()) {
        uiView.detach()
    }
}

/// 装在 `ScrollView` 内容里的 0×0 不可交互视图：找到外层 `UIScrollView`，提供 O(1) 贴底 `setContentOffset`。
private final class TranscriptScrollProbeView: UIView {
    weak var controller: UDTranscriptScrollController? {
        didSet { bindControllerActions() }
    }

    private weak var observedScrollView: UIScrollView?
    private var didRetryAttach = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            detach()
        } else {
            attach()
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if superview != nil, window != nil { attach() }
    }

    func ensureAttached() {
        guard window != nil else { return }
        if observedScrollView == nil {
            attach()
        } else {
            bindControllerActions()
        }
    }

    func attach() {
        guard let scroll = enclosingUIScrollView() else {
            guard !didRetryAttach else { return }
            didRetryAttach = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.didRetryAttach = false
                guard self.window != nil else { return }
                self.attach()
            }
            return
        }
        observedScrollView = scroll
        bindControllerActions()
        controller?.handleAttached(snapshot: nil)
    }

    func detach() {
        didRetryAttach = false
        observedScrollView = nil
        controller?.scrollToBottomAction = nil
        controller?.currentSnapshotProvider = nil
        controller?.handleDetached()
    }

    private func enclosingUIScrollView() -> UIScrollView? {
        var node = superview
        while let current = node {
            if let scroll = current as? UIScrollView { return scroll }
            node = current.superview
        }
        return nil
    }

    private func bindControllerActions() {
        guard let controller else { return }
        controller.scrollToBottomAction = { [weak self] in
            self?.scrollToBottom() ?? false
        }
    }

    private func scrollToBottom() -> Bool {
        guard let scroll = observedScrollView else { return false }
        let insets = scroll.adjustedContentInset
        let targetY = UDTranscriptNativeScrollMath.iOSTargetBottomOffsetY(
            contentHeight: scroll.contentSize.height,
            containerHeight: scroll.bounds.height,
            topInset: insets.top,
            bottomInset: insets.bottom)
        guard abs(scroll.contentOffset.y - targetY) > 0.5 else { return true }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: targetY), animated: false)
        return true
    }
}
#endif
