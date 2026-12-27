#if os(macOS)
import AppKit
import SwiftUI
import UDesignKit
import UniformTypeIdentifiers
import UPaneTree

/// 「分屏里装标签」区域的 AppKit 版，对应 SwiftUI 的 `UPaneGroupArea`，用同一个 `UPaneGroupsModel`。
///
/// ```swift
/// let area = UPaneGroupView(model: model, dragType: .appTab, style: .card)
/// area.descriptor = { tab in UPaneTabDescriptor(title: tab.payload.title) }
/// area.content = { tab, gate in EditorView(tab.payload, gate: gate) }
/// area.onRequestClose = { model.requestClose($0) }
/// ```
///
/// - 先设好闭包再放进窗口：面板、空组占位和标签条右侧控件在第一次进窗口时才建。
/// - `content` 对每个挂着的标签**只调一次**，得到的视图跟着标签走：分屏、合屏、换组只改位置，不重建。标签的内容变了由
///   那个视图自己观察。切到后台时视图是隐藏的（`isHidden`），`gate.isActive` 说它是不是当前那一个。
/// - 面板视图要能被压到比内容窄；撑不下时从左上角起裁掉，不会盖到旁边的组。
/// - 拖放由盖在最上面的透明层统一接：标签条上是排序，正文上是并入或分屏。面板里的编辑器不会抢走标签。
public final class UPaneGroupView<Payload>: NSView {
    public let model: UPaneGroupsModel<Payload>
    public let dragState: UPaneDragState

    public var descriptor: (UPaneTab<Payload>) -> UPaneTabDescriptor = { UPaneTabDescriptor(title: $0.customTitle ?? "") }
    public var content: (UPaneTab<Payload>, ActivePaneGate) -> NSView = { _, _ in NSView() }
    /// 空组的占位。
    public var emptyGroup: (_ groupID: UUID) -> NSView? = { _ in nil }
    /// 标签条右侧的额外控件。
    public var stripAccessory: (_ groupID: UUID) -> NSView? = { _ in nil }
    /// 标签的右键菜单，弹出时现取。
    public var tabMenu: ((UPaneTab<Payload>) -> NSMenu?)?
    /// 关闭**请求**：组件不自己关。
    public var onRequestClose: (UPaneTab<Payload>) -> Void = { _ in }
    /// 标签拖到没有落点接住的地方松手（浏览器的做法是拖出成新窗口）。
    public var onDragEnded: ((_ tabID: UUID, _ screenPoint: NSPoint, _ accepted: Bool) -> Void)?
    /// 某个组换了前台标签之后（组 id）。
    public var onActiveTabChanged: ((UUID) -> Void)?
    /// 本区域标签以外的拖放（文件等）。`onForeignDrop` 返回 true 表示接住了。
    public var foreignDropTypes: [UTType] = [] { didSet { groups.values.forEach { $0.overlay.registerTypes([dragType] + foreignDropTypes) } } }
    public var onForeignDrop: (_ pasteboard: NSPasteboard, _ groupID: UUID, _ zone: PaneDropZone) -> Bool = { _, _, _ in false }

    let dragType: UTType
    let style: UPaneGroupStyle
    let stripHeight: CGFloat
    let showsTabStrip: Bool
    let drawsWells: Bool
    let showsSplitButton: Bool
    let showsActiveGroupRing: Bool
    let splitButtonDirection: UPaneSplitButtonDirection
    let splitButtonIcon: UPaneTabIcon

    // 从下到上四层：组外壳、面板、边框与落点、分隔条。
    private let chromePlane = PanePlaneView(), contentPlane = PanePlaneView(), overlayPlane = PanePlaneView(), splitterPlane = PanePlaneView()
    private(set) var groups: [UUID: Group] = [:]
    private(set) var panes: [UUID: Pane] = [:]
    private(set) var splitters: [UUID: UPaneSplitterView] = [:]
    private var topology: UPaneLayoutTopology?
    private var totalLengths: [UUID: CGFloat] = [:]
    private var observations: [UDObservation] = []
    private var pointerMonitor: Any?

    /// 一个组的外壳、边框和落点层。
    struct Group {
        let chrome: PaneChromeView
        let frame: PaneFrameView
        let overlay: PaneDropView
        var frontTabID: UUID?
        var insets = EdgeInsets()
    }

    /// 一个标签的面板。
    struct Pane {
        let host: PaneHostView
        let gate: ActivePaneGate
        var groupID: UUID
        var isFront: Bool
    }

    private struct Snapshot {
        var topology: UPaneLayoutTopology
        var groups: [UUID: UPaneGroup<Payload>]
        var policy: UPaneGroupsPolicy
        /// 只有 `.activeGroupOnly` 需要；别的档位不读，点进另一组时就不用重排。
        var activeGroupID: UUID?
    }

    /// - Parameters:
    ///   - dragType: 拖拽载荷的 UTType，由 app 声明（见 `UPaneTabDragPayload`）。
    ///   - showsTabStrip: 不画标签条时内容从组的顶边开始（窗口级标签条在别处）。
    ///   - wells: `.card` 下把面板画成卡内凹槽，见 `UPaneWellMetrics`。
    ///   - showsActiveGroupRing: 多组时给活动组画一圈强调色焦点框。
    ///   - dragState: 跨窗口拖标签时，各窗口的标签条和区域共用一份。
    public init(model: UPaneGroupsModel<Payload>, dragType: UTType, style: UPaneGroupStyle = .classic, stripHeight: CGFloat = 38,
                showsTabStrip: Bool = true, wells: Bool = false, showsActiveGroupRing: Bool = false, showsSplitButton: Bool = true,
                splitButtonDirection: UPaneSplitButtonDirection = .horizontal, splitButtonIcon: UPaneTabIcon = .glyph(.tabSplitRight),
                dragState: UPaneDragState = UPaneDragState()) {
        self.model = model
        self.dragType = dragType
        self.style = style
        self.stripHeight = stripHeight
        self.showsTabStrip = showsTabStrip
        self.drawsWells = wells && style.kind == .card
        self.showsActiveGroupRing = showsActiveGroupRing
        self.showsSplitButton = showsSplitButton
        self.splitButtonDirection = splitButtonDirection
        self.splitButtonIcon = splitButtonIcon
        self.dragState = dragState
        super.init(frame: .zero)
        wantsLayer = true
        for plane in [chromePlane, contentPlane, overlayPlane, splitterPlane] { addSubview(plane) }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override var isFlipped: Bool { true }

    // 只设图层底色：整块区域大小的位图，拉伸窗口时每一帧重画、重传一遍要零点几毫秒。
    public override var wantsUpdateLayer: Bool { true }

    public override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = NSColor(style.areaBackground).cgColor }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        pointerMonitor = nil
        guard window != nil else { return }
        // 组内任意一次按下都让它成为活动组。表格、文本框自己吃掉 `mouseDown`，不会往上传，所以在旁边看，不拦。
        pointerMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.focusGroup(under: event) }
            return event
        }
        if observations.isEmpty { startObserving() }
    }

    func focusGroup(under event: NSEvent) {
        guard let window, event.window === window,
              let hit = window.contentView?.hitTest(event.locationInWindow), hit.isDescendant(of: self) else { return }
        let point = convert(event.locationInWindow, from: nil)
        // 分隔条不属于任何一组。
        guard let id = groups.first(where: { $0.value.chrome.frame.contains(point) })?.key else { return }
        model.focusGroup(id)
    }

    // MARK: - 跟随模型

    private func startObserving() {
        observations = [
            UDObservation(reading: { [model] in
                let policy = model.policy
                return Snapshot(topology: model.layoutTopology, groups: model.groups, policy: policy,
                                activeGroupID: policy.keepAlive == .activeGroupOnly ? model.resolvedActiveGroupID : nil)
            }, apply: { [weak self] in self?.reconcile($0) }),
            UDObservation(reading: { [model] in model.resolvedActiveGroupID }, apply: { [weak self] in self?.applyActivity($0) }),
            UDObservation(reading: { [model] in model.root }, apply: { [weak self] _ in self?.needsLayout = true }),
        ]
    }

    private func reconcile(_ snapshot: Snapshot) {
        let ids = snapshot.topology.paneIDs, isSplit = ids.count > 1
        for (id, group) in groups where !ids.contains(id) {
            [group.chrome, group.frame, group.overlay].forEach { $0.removeFromSuperview() }
            groups[id] = nil
        }
        let canSplit = showsSplitButton && (snapshot.policy.splitButtonMaxGroups.map { ids.count < $0 } ?? true)
        var changedFront: [UUID] = []
        for id in ids {
            let tabs = snapshot.groups[id]?.tabs ?? [], front = snapshot.groups[id]?.activeTab?.id
            var group = groups[id] ?? makeGroup(id, front: front)
            if group.frontTabID != front {
                changedFront.append(id)
                group.frontTabID = front
            }
            group.insets = bodyInsets(snapshot.topology.outerEdgesByPaneID[id] ?? .all)
            group.chrome.bodyInsets = group.insets
            group.chrome.show(tabs.map { UTabStripView.Tab(id: $0.id, customTitle: $0.customTitle, isTransient: $0.isTransient) },
                              activeTabID: front, canSplit: canSplit, canCloseEmpty: isSplit)
            group.frame.isSplit = isSplit
            groups[id] = group
        }
        // 藏起旧面板之前先收走它的键盘焦点。
        if !changedFront.isEmpty, snapshot.policy.releasesHiddenEditorFocusOnTabSwitch { UPaneFocusRelease.releaseHiddenEditorFocus() }
        reconcilePanes(snapshot)
        reconcileSplitters(snapshot.topology)
        topology = snapshot.topology
        applyActivity(model.resolvedActiveGroupID)
        needsLayout = true
        changedFront.forEach { onActiveTabChanged?($0) }
    }

    private func reconcilePanes(_ snapshot: Snapshot) {
        let keepAlive = snapshot.policy.keepAlive
        var kept: Set<UUID> = []
        for groupID in snapshot.topology.paneIDs where keepAlive != .activeGroupOnly || groupID == snapshot.activeGroupID {
            guard let group = snapshot.groups[groupID] else { continue }
            for (index, tab) in group.tabs.enumerated() {
                let isFront = index == group.activeIndex
                guard isFront || keepAlive == .allTabs else { continue }
                kept.insert(tab.id)
                if panes[tab.id] == nil {
                    let gate = ActivePaneGate(isActive: isFront && model.resolvedActiveGroupID == groupID)
                    let host = PaneHostView(content(tab, gate))
                    contentPlane.addSubview(host)
                    panes[tab.id] = Pane(host: host, gate: gate, groupID: groupID, isFront: isFront)
                }
                panes[tab.id]?.groupID = groupID
                panes[tab.id]?.isFront = isFront
                panes[tab.id]?.host.isHidden = !isFront
            }
        }
        for (id, pane) in panes where !kept.contains(id) {
            pane.gate.isActive = false
            pane.host.removeFromSuperview()
            panes[id] = nil
        }
    }

    private func reconcileSplitters(_ topology: UPaneLayoutTopology) {
        let ids = Set(topology.splitters.map(\.splitID))
        for (id, splitter) in splitters where !ids.contains(id) {
            splitter.removeFromSuperview()
            splitters[id] = nil
        }
        for item in topology.splitters where splitters[item.splitID] == nil {
            let id = item.splitID
            let splitter = UPaneSplitterView(orientation: item.direction == .horizontal ? .vertical : .horizontal, showsGrip: drawsWells)
            splitter.readFraction = { [model] in model.currentFraction(for: id) }
            splitter.readTotalLength = { [weak self] in self?.totalLengths[id] ?? 0 }
            splitter.writeFraction = { [weak self] in
                self?.model.setFraction($0, splitID: id)
                self?.needsLayout = true
            }
            splitters[id] = splitter
            splitterPlane.addSubview(splitter)
        }
    }

    private func applyActivity(_ active: UUID?) {
        for (id, group) in groups {
            group.chrome.strip.isActiveGroup = id == active
            group.frame.isActive = id == active
        }
        for pane in panes.values {
            let isActive = pane.isFront && pane.groupID == active
            if pane.gate.isActive != isActive { pane.gate.isActive = isActive }
        }
    }

    // MARK: - 一个组

    private func makeGroup(_ id: UUID, front: UUID?) -> Group {
        let strip = UTabStripView(stripID: id, dragType: dragType, height: stripHeight, style: style, dragState: dragState)
        let model = model
        strip.descriptor = { [weak self] tabID in
            guard let self, let tab = model.tab(tabID) else { return UPaneTabDescriptor(title: "") }
            return descriptor(tab)
        }
        strip.onActivate = { tabID in
            if let at = model.locateTab(tabID) { model.activateTab(groupID: at.groupID, index: at.index) }
        }
        strip.onRequestClose = { [weak self] tabID in
            if let tab = model.tab(tabID) { self?.onRequestClose(tab) }
        }
        strip.onMove = { tabID, slot in
            // 别的区域来的标签：按「并入这一组」交给模型的外来标签钩子。
            if model.locateTab(tabID) == nil { model.moveTab(tabID, toGroup: id, zone: .center) } else { model.moveTab(tabID, to: slot, inGroup: id) }
        }
        strip.onDragEnded = { [weak self] in self?.onDragEnded?($0, $1, $2) }
        strip.menuProvider = { [weak self] tabID in model.tab(tabID).flatMap { self?.tabMenu?($0) } }

        let chrome = PaneChromeView(strip: strip, style: style, stripHeight: showsTabStrip ? stripHeight : 0, accessory: stripAccessory(id), splitIcon: splitButtonIcon)
        chrome.makeEmptyView = { [weak self] in self?.emptyGroup(id) }
        chrome.onSplit = { [weak self, weak chrome] in
            guard let self, let chrome else { return }
            model.splitGroup(id, direction: splitDirection(for: chrome.bounds.size))
        }
        chrome.onCloseEmpty = { _ = model.closeEmptyGroup(groupID: id) }

        let frame = PaneFrameView(isWell: drawsWells, showsActiveRing: showsActiveGroupRing)
        let overlay = PaneDropView(groupID: id, strip: showsTabStrip ? strip : nil, stripHeight: showsTabStrip ? stripHeight : 0, dragType: dragType, dragState: dragState)
        overlay.registerTypes([dragType] + foreignDropTypes)
        overlay.onDrop = { model.moveTab($0, toGroup: id, zone: $1) }
        overlay.onForeignDrop = { [weak self] in self?.onForeignDrop($0, id, $1) ?? false }
        chromePlane.addSubview(chrome)
        overlayPlane.addSubview(frame)
        overlayPlane.addSubview(overlay)
        return Group(chrome: chrome, frame: frame, overlay: overlay, frontTabID: front)
    }

    func splitDirection(for size: CGSize) -> SplitDirection {
        switch splitButtonDirection {
        case .horizontal: .horizontal
        case .vertical: .vertical
        case .automatic: size.width >= size.height ? .horizontal : .vertical
        }
    }

    // MARK: - 排版

    private func bodyInsets(_ edges: UPaneOuterEdges) -> EdgeInsets {
        let top = showsTabStrip ? stripHeight : 0
        return drawsWells ? UPaneGroupGeometry.wellInsets(outerEdges: edges, stripHeight: top) : EdgeInsets(top: top, leading: 0, bottom: 0, trailing: 0)
    }

    public override func layout() {
        super.layout()
        // 还没有大小：往里缩会得到无穷大的矩形。
        guard !bounds.isEmpty else { return }
        for plane in subviews { plane.frame = bounds }
        let layout = model.root.frames(in: bounds)
        totalLengths = Dictionary(layout.splitters.map { ($0.splitID, $0.totalLength) }, uniquingKeysWith: { $1 })
        var bodies: [UUID: CGRect] = [:]
        for pane in layout.panes {
            guard let group = groups[pane.paneID] else { continue }
            let body = UPaneGroupGeometry.rect(pane.rect, insetBy: group.insets)
            bodies[pane.paneID] = body
            group.chrome.frame = pane.rect
            group.overlay.frame = pane.rect
            group.frame.frame = drawsWells ? body : pane.rect
            // SwiftUI 的标签条、落点和这里共用一份状态时，那边按这张表判分区。
            dragState.groupBounds[pane.paneID] = CGRect(origin: .zero, size: pane.rect.size)
        }
        for pane in panes.values {
            // 后台面板等切到前台再排：拖分隔条、缩放窗口时不为看不见的内容付排版的钱。
            guard let body = bodies[pane.groupID], pane.isFront || pane.host.frame.isEmpty else { continue }
            pane.host.frame = body
        }
        for item in layout.splitters { splitters[item.splitID]?.frame = item.rect }
    }
}

// MARK: - 层与面板宿主

/// 一层：自己不接事件，空处的按下落到下面那层。
final class PanePlaneView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

private extension CGSize {
    /// 够摆一块正经内容。窗口还没排完时会先给几十点宽的中间尺寸，按它排只会报约束冲突。
    var isUsable: Bool { width >= 60 && height >= 40 }
}

final class PaneHostView: NSView {
    private let content: NSView

    init(_ content: NSView) {
        self.content = content
        super.init(frame: .zero)
        clipsToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    override var isFlipped: Bool { true }

    /// 有了大小再放内容：内容用约束排的话，按零宽零高排会报一串约束冲突，打开一扇窗口多花几十毫秒。
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard content.superview !== self, newSize.isUsable else { return }
        content.frame = bounds
        addSubview(content)
    }
}

/// 自绘、颜色跟随深浅色和强调色的薄视图。
class PaneDrawingView: NSView {
    private var accent: UDObservation?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        accent = UDObservation { [weak self] in
            _ = (UD.accentInk, UD.accentLine, UD.accentDivider)
            self?.needsDisplay = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    override var isFlipped: Bool { true }

    /// 大小变了要不要重画。内容能拉伸、或什么都没画的，不用。
    var redrawsOnResize: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size, redrawsOnResize { needsDisplay = true }
        super.setFrameSize(newSize)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: - 组外壳

/// 标签条、右侧按钮、空组占位。
final class PaneChromeView: NSView {
    let strip: UTabStripView
    var bodyInsets = EdgeInsets() { didSet { if bodyInsets != oldValue { needsLayout = true } } }
    var makeEmptyView: () -> NSView? = { nil }
    var onSplit: () -> Void = {}
    var onCloseEmpty: () -> Void = {}

    let splitButton: UDGlyphButtonView
    let closeEmptyButton: UDGlyphButtonView
    private(set) var emptyView: NSView?
    private let header: PaneHeaderView
    private let splitItem: NSView, closeItem: NSView

    init(strip: UTabStripView, style: UPaneGroupStyle, stripHeight: CGFloat, accessory: NSView?, splitIcon: UPaneTabIcon) {
        self.strip = strip
        let isCard = style.kind == .card
        func button(_ icon: UIconRef, iconSize: CGFloat, name: String, help: String) -> UDGlyphButtonView {
            let button = UDGlyphButtonView(icon: icon, size: isCard ? CGSize(width: 26, height: 26) : CGSize(width: 33, height: max(stripHeight - 1, 0)),
                                           iconSize: iconSize, radius: isCard ? 6 : 0, help: help)
            button.setAccessibilityLabel(name)
            return button
        }
        splitButton = button(splitIcon.ref ?? .glyph(.tabSplitRight), iconSize: 14,
                             name: String(localized: "拆分分组", bundle: ModuleBundle.bundle, comment: "标签条右侧图标钮的辅助功能名字：在旁边开一个新的分屏分组"),
                             help: String(localized: "拆分出一个新分组（⌘\\，或直接拖动标签到区域边缘）", bundle: ModuleBundle.bundle))
        closeEmptyButton = button(.sf("xmark"), iconSize: 11,
                                  name: String(localized: "关闭空分组", bundle: ModuleBundle.bundle, comment: "标签条右侧图标钮的辅助功能名字：收掉这个没有标签的分屏分组"),
                                  help: String(localized: "关闭这个空分组（⌘W）", bundle: ModuleBundle.bundle))
        // 老样式的按钮前面有一条竖线。
        func item(_ button: NSView) -> NSView {
            guard !isCard else { return button }
            let row = NSStackView(views: [PaneRuleView(), button])
            row.spacing = 0
            return row
        }
        splitItem = item(splitButton)
        closeItem = item(closeEmptyButton)
        let trailing = NSStackView(views: [accessory, closeItem, splitItem].compactMap { $0 })
        trailing.spacing = isCard ? 2 : 0
        header = PaneHeaderView(style: style, height: stripHeight)
        super.init(frame: .zero)
        clipsToBounds = true
        header.isHidden = stripHeight == 0
        addSubview(header)
        splitButton.onPress = { [weak self] in self?.onSplit() }
        closeEmptyButton.onPress = { [weak self] in self?.onCloseEmpty() }

        // 标签条占满剩下的宽度；组窄到连按钮都放不下时从右边裁掉。
        strip.setContentHuggingPriority(.init(1), for: .horizontal)
        trailing.setHuggingPriority(.defaultHigh, for: .horizontal)
        for view in [strip, trailing] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        let padding: CGFloat = isCard ? 8 : 0
        let end = trailing.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -padding)
        end.priority = .init(499)
        NSLayoutConstraint.activate([strip.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: padding), strip.topAnchor.constraint(equalTo: header.topAnchor),
                                     strip.heightAnchor.constraint(equalToConstant: stripHeight), trailing.leadingAnchor.constraint(equalTo: strip.trailingAnchor, constant: isCard ? 2 : 0),
                                     trailing.centerYAnchor.constraint(equalTo: strip.centerYAnchor), end])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    override var isFlipped: Bool { true }

    func show(_ tabs: [UTabStripView.Tab], activeTabID: UUID?, canSplit: Bool, canCloseEmpty: Bool) {
        strip.show(tabs, activeTabID: activeTabID)
        splitItem.isHidden = !canSplit
        closeItem.isHidden = !(tabs.isEmpty && canCloseEmpty)
        if !tabs.isEmpty {
            emptyView?.removeFromSuperview()
            emptyView = nil
        } else if emptyView == nil, let view = makeEmptyView() {
            view.translatesAutoresizingMaskIntoConstraints = true
            view.autoresizingMask = []
            view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
            addSubview(view)
            emptyView = view
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: header.height)
        let body = UPaneGroupGeometry.rect(bounds, insetBy: bodyInsets)
        if body.size.isUsable { emptyView?.frame = body }
    }
}

/// 标签条的底：老样式是面板色加底线，卡片样式透出卡面，按需画底线。
private final class PaneHeaderView: PaneDrawingView {
    let height: CGFloat
    private let style: UPaneGroupStyle

    init(style: UPaneGroupStyle, height: CGFloat) {
        self.style = style
        self.height = height
        super.init()
        clipsToBounds = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if style.kind == .classic {
            NSColor(UD.panel).setFill()
            bounds.fill()
        }
        guard style.kind == .classic || style.stripDivider else { return }
        NSColor(UD.border).setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

private final class PaneRuleView: PaneDrawingView {
    override var intrinsicContentSize: NSSize { NSSize(width: 1, height: NSView.noIntrinsicMetric) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(UD.border).setFill()
        bounds.fill()
    }
}

// MARK: - 边框

/// 盖在面板上的边框：凹槽的圆角帽与轮廓、活动组的焦点框。圆角用卡面色的角帽盖出来，不给面板挂遮罩（终端每帧都要多走一遍离屏合成）。
final class PaneFrameView: PaneDrawingView {
    var isSplit = false { didSet { if isSplit != oldValue { needsDisplay = true } } }
    var isActive = false { didSet { if isActive != oldValue { needsDisplay = true } } }
    private let isWell: Bool
    private let showsActiveRing: Bool

    init(isWell: Bool, showsActiveRing: Bool) {
        self.isWell = isWell
        self.showsActiveRing = showsActiveRing
        super.init()
    }

    var showsRing: Bool { showsActiveRing && isSplit && isActive }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // 四角固定、中间拉伸的一小张图：面板多大都用同一张，拉伸窗口时不用重画。
    override var redrawsOnResize: Bool { false }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        guard isWell || showsRing else { return layer.contents = nil }
        let radius = isWell ? UPaneWellMetrics.radius : 6
        // 连续曲率的圆角比半径伸得更远。
        let margin = ceil(radius * 1.6) + 1, side = margin * 2 + 1, scale = window?.backingScaleFactor ?? 2
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { [self] rect in
            paint(rect, radius: radius)
            return true
        }
        effectiveAppearance.performAsCurrentDrawingAppearance { layer.contents = image.layerContents(forContentsScale: scale) }
        layer.contentsScale = scale
        layer.contentsCenter = CGRect(x: margin / side, y: margin / side, width: 1 / side, height: 1 / side)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    private func paint(_ bounds: NSRect, radius: CGFloat) {
        if isWell, let context = NSGraphicsContext.current?.cgContext {
            context.addRect(bounds)
            context.addPath(UDNativeDrawing.roundedPath(bounds, radius: radius))
            context.setFillColor(NSColor(UPaneWellMetrics.cardFill).cgColor)
            context.fillPath(using: .evenOdd)
            if isSplit { ring(bounds, radius, NSColor(UPaneWellMetrics.paneRing), width: 1) }
        }
        if showsRing { ring(bounds, radius, NSColor(UD.accentLine), width: 1.5) }
    }

    private func ring(_ bounds: NSRect, _ radius: CGFloat, _ color: NSColor, width: CGFloat) {
        UDNativeDrawing.stroke(UDNativeDrawing.roundedPath(bounds.insetBy(dx: width / 2, dy: width / 2), radius: radius - width / 2), color, width: width)
    }
}

// MARK: - 落点

/// 盖满一个组的透明落点层，兼画投放区高亮。找落点不看 `hitTest`，所以它对鼠标透明、仍接得住拖放。
final class PaneDropView: PaneDrawingView {
    var onDrop: (_ tabID: UUID, _ zone: PaneDropZone) -> Void = { _, _ in }
    var onForeignDrop: (_ pasteboard: NSPasteboard, _ zone: PaneDropZone) -> Bool = { _, _ in false }

    private(set) var zone: PaneDropZone? { didSet { if zone != oldValue { needsDisplay = true } } }
    private let groupID: UUID
    private weak var strip: UTabStripView?
    private let stripHeight: CGFloat
    private let dragType: UTType
    private let dragState: UPaneDragState
    private var types: [UTType] = []
    private var observation: UDObservation?

    init(groupID: UUID, strip: UTabStripView?, stripHeight: CGFloat, dragType: UTType, dragState: UPaneDragState) {
        self.groupID = groupID
        self.strip = strip
        self.stripHeight = stripHeight
        self.dragType = dragType
        self.dragState = dragState
        super.init()
        observation = UDObservation { [weak self] in
            self?.zone = paneDropHighlightZone(groupID: groupID, draggingTabID: dragState.draggingTabID,
                                               draggingSourceGroupID: dragState.draggingSourceGroupID, hover: dragState.hover)
        }
    }

    func registerTypes(_ types: [UTType]) {
        self.types = types
        registerForDraggedTypes(types.map { NSPasteboard.PasteboardType($0.identifier) })
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // 没有拖放时什么都不画，也就不留一张和面板一样大的位图。
    override var redrawsOnResize: Bool { zone != nil }
    override var wantsUpdateLayer: Bool { zone == nil }
    override func updateLayer() { layer?.contents = nil }

    private func isOverStrip(_ sender: any NSDraggingInfo) -> Bool { convert(sender.draggingLocation, from: nil).y < stripHeight }

    private func track(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if isOverStrip(sender) {
            if let strip, UTabStripDrop.accepts(sender.draggingPasteboard, dragType) { return strip.draggingUpdated(sender) }
            clearHover()
            return []
        }
        guard sender.draggingPasteboard.canReadItem(withDataConformingToTypes: types.map(\.identifier)) else { return [] }
        // 离开标签条进了正文：标签条上让出来的位置收回去。
        dragState.setReorderPreview(nil)
        if let zone = paneDropZone(at: convert(sender.draggingLocation, from: nil), in: bounds) {
            dragState.setHover(PaneDragHoverTarget(groupID: groupID, zone: zone))
        }
        return .move
    }

    /// 只清自己写的：旁边那组可能已经接手了。
    private func clearHover() {
        if dragState.hover?.groupID == groupID { dragState.setHover(nil) }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        clearHover()
        strip?.draggingExited(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        if isOverStrip(sender) {
            guard let strip, UTabStripDrop.accepts(pasteboard, dragType) else { return false }
            return strip.performDragOperation(sender)
        }
        let zone = paneDropZone(at: convert(sender.draggingLocation, from: nil), in: bounds) ?? .center
        let source = dragState.draggingTabID ?? UTabStripDrop.tabID(in: pasteboard, dragType)
        dragState.end()
        guard let source else { return onForeignDrop(pasteboard, zone) }
        onDrop(source, zone)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let zone else { return }
        let color = NSColor(UD.accentInk), edge: CGFloat = 4
        var half = bounds, line = bounds
        switch zone {
        case .center:
            UDNativeDrawing.fill(UDNativeDrawing.roundedPath(bounds, radius: 8), color.withAlphaComponent(0.06))
            return UDNativeDrawing.stroke(UDNativeDrawing.roundedPath(bounds.insetBy(dx: 1, dy: 1), radius: 7), color, width: 2)
        case .top:
            half.size.height /= 2
            line.size.height = edge
        case .bottom:
            half = CGRect(x: 0, y: bounds.midY, width: bounds.width, height: bounds.height / 2)
            line = CGRect(x: 0, y: bounds.maxY - edge, width: bounds.width, height: edge)
        case .leading:
            half.size.width /= 2
            line.size.width = edge
        case .trailing:
            half = CGRect(x: bounds.midX, y: 0, width: bounds.width / 2, height: bounds.height)
            line = CGRect(x: bounds.maxX - edge, y: 0, width: edge, height: bounds.height)
        }
        color.withAlphaComponent(0.10).setFill()
        half.fill(using: .sourceOver)
        color.setFill()
        line.fill()
    }
}

// MARK: - 分隔条

/// 两组之间可拖动的分隔条，对应 SwiftUI 的 `UPaneSplitter`。平时是 1pt 线，悬停和拖动时叠一条 3pt 强调色；
/// `showsGrip`（凹槽样式）时平时不画，悬停浮出一枚小把手。对辅助功能是一根滑杆，一次挪 5%。
public final class UPaneSplitterView: NSView {
    public typealias Orientation = UPaneSplitter.Orientation

    public var readFraction: () -> Double = { 0.5 } { didSet { tracking.readFraction = readFraction } }
    /// 可拖的总长：两侧加起来的长度。
    public var readTotalLength: () -> CGFloat = { 0 } { didSet { tracking.readTotalLength = readTotalLength } }
    public var writeFraction: (Double) -> Void = { _ in } { didSet { tracking.writeFraction = writeFraction } }
    public var minFraction = 0.15 { didSet { tracking.minFraction = minFraction } }
    public var maxFraction = 0.85 { didSet { tracking.maxFraction = maxFraction } }

    let tracking = UPaneSplitterTrackingView()
    private let line: Line
    private let highlight: Line
    private let interaction = UPaneSplitterInteractionState()
    private let orientation: Orientation
    private let showsGrip: Bool
    private var observation: UDObservation?

    public init(orientation: Orientation, showsGrip: Bool = false) {
        self.orientation = orientation
        self.showsGrip = showsGrip
        line = Line { NSColor(UD.border) }
        highlight = Line { [interaction] in
            showsGrip ? NSColor(interaction.isDragging ? UD.accentInk : UD.text4) : NSColor(UD.accentDivider)
        }
        super.init(frame: .zero)
        tracking.orientation = orientation
        tracking.interaction = interaction
        line.isHidden = showsGrip
        highlight.alphaValue = 0
        for view in [line, highlight, tracking] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(UPaneSplitter.accessibilityName(for: orientation))
        observation = UDObservation { [weak self, interaction] in
            let shows = interaction.isDragging || interaction.isHovering
            guard let self else { return }
            highlight.needsDisplay = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = self.window == nil ? 0 : 0.16
                self.highlight.animator().alphaValue = shows ? 1 : 0
            }
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override var isFlipped: Bool { true }

    public override func layout() {
        super.layout()
        tracking.frame = bounds
        func band(_ thickness: CGFloat, length: CGFloat? = nil) -> CGRect {
            let isVertical = orientation == .vertical
            let size = isVertical ? CGSize(width: thickness, height: length ?? bounds.height) : CGSize(width: length ?? bounds.width, height: thickness)
            return backingAlignedRect(CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height), options: .alignAllEdgesNearest)
        }
        line.frame = band(1)
        highlight.frame = showsGrip ? band(UPaneWellMetrics.gripThickness, length: UPaneWellMetrics.gripLength) : band(UDPaneDividerHighlight.thickness)
        highlight.isRounded = showsGrip
    }

    public override func accessibilityValue() -> Any? { NSNumber(value: readFraction()) }
    public override func accessibilityValueDescription() -> String? { readFraction().formatted(.percent.precision(.fractionLength(0))) }
    public override func accessibilityMinValue() -> Any? { NSNumber(value: minFraction) }
    public override func accessibilityMaxValue() -> Any? { NSNumber(value: maxFraction) }
    public override func accessibilityPerformIncrement() -> Bool { nudge(UPaneSplitter.accessibilityStep) }
    public override func accessibilityPerformDecrement() -> Bool { nudge(-UPaneSplitter.accessibilityStep) }

    private func nudge(_ step: Double) -> Bool {
        writeFraction(min(max(readFraction() + step, minFraction), maxFraction))
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }

    private final class Line: PaneDrawingView {
        var isRounded = false
        private let color: () -> NSColor

        init(_ color: @escaping () -> NSColor) {
            self.color = color
            super.init()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            UDNativeDrawing.fill(UDNativeDrawing.roundedPath(bounds, radius: isRounded ? min(bounds.width, bounds.height) / 2 : 0), color())
        }
    }
}
#endif
