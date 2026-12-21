#if os(macOS)
import AppKit
import os
import SwiftUI
import UAppKitBridge
import UDesignKit
import UniformTypeIdentifiers
import UPaneTree

/// 标签栏 chrome 与正文区域的共享几何。`stripHeight` 包含底部发丝线；相邻的
/// toolbar 只要使用同一高度，分隔线就会落在同一条基线上。
nonisolated enum UPaneGroupGeometry {
    static func contentRect(in paneRect: CGRect, stripHeight: CGFloat) -> CGRect {
        CGRect(
            x: paneRect.minX,
            y: paneRect.minY + stripHeight,
            width: paneRect.width,
            height: max(0, paneRect.height - stripHeight))
    }
}

/// 分屏按钮的方向。
public enum UPaneSplitButtonDirection: Sendable, Hashable {
    case horizontal          // 向右开新组
    case vertical            // 向下开新组
    /// 按组当前长宽比自动选：宽多于高就左右分，否则上下分（uTerm 的 `autoSplitDirection`）。
    case automatic
}

/// 「分屏里装标签」的区域视图：`LayoutNode` 摊平成一个扁平 ZStack，叶子是带
/// 标签条的组。标签可自由拖动 —— 投到组中心 = 并入该组，投到边缘 = 在那侧分屏，
/// 投到另一个 chip = 插到它的槽位。
///
/// **内部是四层扁平结构，顺序与 zIndex 不能改：**
/// 1. 组外壳（标签条 + 空态占位 + 组级落点区），按摊平矩形定位
/// 2. **所有组的所有标签的面板**，按 `tab.id` 定身份，`zIndex(isFront ? 1 : 0)`
/// 3. 投放高亮（只画高亮的薄视图），`zIndex(2)`
/// 4. 分隔条，`zIndex(3)`
///
/// 第 2 层是关键。递归渲染时把内容挂在各自的组子树里，那么分屏、合屏、把标签
/// 拖进另一组，都会改变面板在视图树里的路径 —— SwiftUI 只能整棵拆掉重建。
/// uTable 实测（30 列 × 100 行的数据网格）：重建一个面板 ≈350ms，拆掉 ≈180ms，
/// 而摊平后的纯 resize ≈60ms。摊平之后每个标签的面板只出现一次、身份就是
/// `tab.id`，换组 / 分屏 / 合屏于是只是改 frame，重排而不重建。
public struct UPaneGroupArea<Payload, Content: View, EmptyGroup: View, StripAccessory: View, TabMenu: View>: View {
    private let model: UPaneGroupsModel<Payload>
    private let dragType: UTType
    private let stripHeight: CGFloat
    private let showsSplitButton: Bool
    private let showsActiveGroupRing: Bool
    private let splitButtonDirection: UPaneSplitButtonDirection
    private let splitButtonIcon: UPaneTabIcon
    private let descriptor: (UPaneTab<Payload>) -> UPaneTabDescriptor
    private let content: (UPaneTab<Payload>, Bool) -> Content
    private let emptyGroup: (UUID) -> EmptyGroup
    private let onRequestClose: (UPaneTab<Payload>) -> Void
    private let stripAccessory: (UUID) -> StripAccessory
    private let tabMenu: (UPaneTab<Payload>) -> TabMenu
    private let foreignDropTypes: [UTType]
    private let onForeignDrop: (_ providers: [NSItemProvider], _ groupID: UUID, _ zone: PaneDropZone) -> Bool
    private let onActiveTabChanged: ((UUID) -> Void)?

    /// 本区域的拖拽会话状态，所有组共享一份。外面注入了共享实例（`uPaneSharedDragState`）时用那一份。
    @State private var ownDragState = UPaneDragState()
    /// 布局阶段回写的各分隔条可用轴长（无观察），拖动起点直接读取。
    @State private var layoutMetrics = UPaneLayoutMetrics()
    @Environment(\.uPaneSharedDragState) private var sharedDragState
    private var dragState: UPaneDragState { sharedDragState ?? ownDragState }
    /// 组标签条画不画（`.uPaneGroupTabStrip(_:)` 注入，默认画）。
    @Environment(\.uPaneGroupTabStrip) private var tabStripVisibility
    /// 视觉风格（`.uPaneGroupStyle(_:)` 注入，默认 `.classic`）。
    @Environment(\.uPaneGroupStyle) private var style
    /// `.card` 下是否把面板画成卡内凹槽（`.uPaneGroupWells()` 注入，见 `UPaneWellMetrics`）。
    @Environment(\.uPaneGroupWells) private var wellsEnabled

    private var drawsWells: Bool { style.kind == .card && wellsEnabled }

    /// 测试用：换上一份外面持有的拖拽会话状态，好断言 `groupBounds` 之类的共享表。
    /// `@State` 只在第一次建视图时取初值，所以要在视图挂上去之前调用。
    func withDragState(_ state: UPaneDragState) -> Self {
        var copy = self
        copy._ownDragState = State(initialValue: state)
        return copy
    }

    /// 完整初始化器。带默认值的便捷版本见下方 extension。
    public init(
        model: UPaneGroupsModel<Payload>,
        /// 拖拽载荷的专属 UTType。**必须由 app 传入** —— `UTType(exportedAs:)`
        /// 要求在各自的 Info.plist 里登记 `UTExportedTypeDeclarations`。
        dragType: UTType,
        /// 标签条高度。uTable 38（与侧栏、AI 面板头对齐），uTerm 现在 36。
        stripHeight: CGFloat = 38,
        showsSplitButton: Bool = true,
        /// 活动组四周画一圈 1.5px accent 圆角焦点框（只在多组时画）。uTerm 的
        /// 预览区 / 终端区靠它认「焦点在哪一格」；uTable 只用 chip 顶条，默认关。
        showsActiveGroupRing: Bool = false,
        splitButtonDirection: UPaneSplitButtonDirection = .horizontal,
        /// 分屏按钮的图标。默认沿用 uTable 设计稿那枚自绘的「向右拆分」。
        splitButtonIcon: UPaneTabIcon = .glyph(.tabSplitRight),
        /// 每个 chip 自己 body 内求值 —— 见 `UPaneTabDescriptor` 的说明。
        descriptor: @escaping (UPaneTab<Payload>) -> UPaneTabDescriptor,
        /// 面板内容。`isFront` 为 false 的标签在 `.allTabs` 保活下仍然被挂载，
        /// 只是透明、不可命中。
        @ViewBuilder content: @escaping (UPaneTab<Payload>, _ isFront: Bool) -> Content,
        /// 空组占位。
        @ViewBuilder emptyGroup: @escaping (_ groupID: UUID) -> EmptyGroup,
        /// 关闭**请求**。**不是**「已关闭」—— 组件不自己关。
        ///
        /// uTable 的关闭是同步的，传 `{ tab in model.locateTab(tab.id).map { … } }`
        /// 即可；uTerm 预览区的关闭是模态 + 异步的（脏文件先弹三选一，选「保存」
        /// 时起一个 Task，保存成功才真的关，失败就不关）。组件若自己在 × 里调
        /// `closeTab`，这条流程就没地方插了。
        onRequestClose: @escaping (UPaneTab<Payload>) -> Void,
        /// 标签条右侧的额外按钮（uTerm 终端区的「＋新建终端」）。
        @ViewBuilder stripAccessory: @escaping (_ groupID: UUID) -> StripAccessory,
        /// chip 的右键菜单（uTerm 预览区的「关闭其他 / 右侧 / 全部 / 拷贝路径」）。
        @ViewBuilder tabMenu: @escaping (UPaneTab<Payload>) -> TabMenu,
        /// 外来拖拽（不是本区域标签）的落点钩子。返回 true 表示已消费。
        foreignDropTypes: [UTType] = [],
        onForeignDrop: @escaping (_ providers: [NSItemProvider], _ groupID: UUID, _ zone: PaneDropZone) -> Bool = { _, _, _ in false },
        /// 某个组切了前台标签之后的回调（组 id）。组件自己已按
        /// `policy.releasesHiddenEditorFocusOnTabSwitch` 处理隐藏编辑器的 first
        /// responder；这个钩子留给 app 的其余清理。
        onActiveTabChanged: ((UUID) -> Void)? = nil
    ) {
        self.model = model
        self.dragType = dragType
        self.stripHeight = stripHeight
        self.showsSplitButton = showsSplitButton
        self.showsActiveGroupRing = showsActiveGroupRing
        self.splitButtonDirection = splitButtonDirection
        self.splitButtonIcon = splitButtonIcon
        self.descriptor = descriptor
        self.content = content
        self.emptyGroup = emptyGroup
        self.onRequestClose = onRequestClose
        self.stripAccessory = stripAccessory
        self.tabMenu = tabMenu
        self.foreignDropTypes = foreignDropTypes
        self.onForeignDrop = onForeignDrop
        self.onActiveTabChanged = onActiveTabChanged
    }

    /// `stripHeight` 是标签栏 chrome 的完整高度；底部发丝线画在这个高度内部，
    /// 所以内容区直接从 `stripHeight` 开始。若再额外加 1pt，会让它比同高的相邻
    /// toolbar 多出一行，三栏底线无法落在同一条基线上。
    private var contentTopInset: CGFloat { tabStripVisibility == .hidden ? 0 : stripHeight }

    public var body: some View {
        let topology = model.layoutTopology
        let wells = drawsWells
        let multi = topology.paneIDs.count > 1
        let mounted = mountedTabs(in: topology)

        UPaneLayoutContainer(
            model: model,
            stripHeight: contentTopInset,
            drawsWells: wells,
            layoutMetrics: layoutMetrics
        ) {
            ForEach(topology.paneIDs, id: \.self) { paneID in
                UPaneGroupChrome(
                    model: model,
                    groupBox: model.groupBox(for: paneID),
                    dragState: dragState,
                    groupID: paneID,
                    dragType: dragType,
                    foreignDropTypes: foreignDropTypes,
                    stripHeight: stripHeight,
                    showsTabStrip: tabStripVisibility == .visible,
                    style: style,
                    bodyInsets: bodyInsets(for: topology.outerEdgesByPaneID[paneID] ?? .all),
                    showsSplitButton: showsSplitButton,
                    splitButtonDirection: splitButtonDirection,
                    splitButtonIcon: splitButtonIcon,
                    descriptor: descriptor,
                    emptyGroup: emptyGroup,
                    onRequestClose: onRequestClose,
                    stripAccessory: stripAccessory,
                    tabMenu: tabMenu,
                    onForeignDrop: onForeignDrop,
                    onActiveTabChanged: onActiveTabChanged)
                    .layoutValue(key: UPaneLayoutRoleKey.self, value: .groupChrome(paneID))
            }
            ForEach(mounted) { item in
                UPaneContentHost(
                    model: model,
                    groupBox: model.groupBox(for: item.groupID),
                    dragState: dragState,
                    item: item,
                    dragType: dragType,
                    foreignDropTypes: foreignDropTypes,
                    content: content,
                    onForeignDrop: onForeignDrop)
                    .layoutValue(key: UPaneLayoutRoleKey.self, value: .contentHost(groupID: item.groupID))
                    .zIndex(item.isFront ? 1 : 0)
            }
            if wells {
                // 凹槽外框（角帽 / 日间窗格轮廓 / 活动组 accent 框）按组画一份，
                // 盖在面板之上、投放高亮之下。
                ForEach(topology.paneIDs, id: \.self) { paneID in
                    UPaneWellChrome(
                        groupBox: model.groupBox(for: paneID),
                        showsRings: multi,
                        showsActiveRing: showsActiveGroupRing && multi)
                        .layoutValue(key: UPaneLayoutRoleKey.self, value: .wellChrome(paneID))
                        .zIndex(1.5)
                }
            } else if showsActiveGroupRing, multi {
                ForEach(topology.paneIDs, id: \.self) { paneID in
                    PaneFocusRing(groupBox: model.groupBox(for: paneID))
                        .layoutValue(key: UPaneLayoutRoleKey.self, value: .focusRing(paneID))
                        .zIndex(2)
                }
            }
            ForEach(topology.paneIDs, id: \.self) { paneID in
                PaneDropOverlay(groupID: paneID, dragState: dragState)
                    .layoutValue(key: UPaneLayoutRoleKey.self, value: .dropOverlay(paneID))
                    .zIndex(2)
            }
            ForEach(topology.splitters) { splitter in
                let splitID = splitter.splitID
                UPaneAreaSplitter(
                    orientation: splitter.direction == .horizontal ? .vertical : .horizontal,
                    fractionBox: model.fractionBox(for: splitID),
                    readFraction: { [model] in model.currentFraction(for: splitID) },
                    readTotalLength: { [layoutMetrics] in layoutMetrics.totalLength(for: splitID) },
                    writeFraction: { [model] in model.setFraction($0, splitID: splitID) })
                    .layoutValue(key: UPaneLayoutRoleKey.self, value: .splitter(splitID))
                    .zIndex(3)
            }
        }
        // 组塌缩出树就把它在 `groupBounds` 里那一格删掉：每次分屏都铸新 id，不删的话这张表
        // 只涨不跌。在这里按树上现有的组整表收，不靠组外壳的 `onDisappear` —— 那个回调
        // 什么时候发由 SwiftUI 定，可能拖到很久以后。
        .onChange(of: topology.paneIDs) { _, ids in
            dragState.pruneGroupBounds(keeping: Set(ids))
        }
        .background(style.areaBackground)
    }

    /// 组矩形里正文（面板 / 空态）相对组矩形的内缩。默认只让出标签条；凹槽模式另把
    /// 贴区域外缘的三边各缩 6pt。按纯拓扑外缘算，拖分隔条或改窗口尺寸都不会令其变化。
    private func bodyInsets(for outerEdges: UPaneOuterEdges) -> EdgeInsets {
        guard drawsWells else {
            return EdgeInsets(top: contentTopInset, leading: 0, bottom: 0, trailing: 0)
        }
        return UPaneGroupGeometry.wellInsets(outerEdges: outerEdges, stripHeight: contentTopInset)
    }

    /// 该挂载哪些标签的面板。每个标签只出现一次、身份就是 `tab.id` —— 换组只换 frame。
    /// 挂多少由 `policy.keepAlive` 决定。
    private func mountedTabs(in topology: UPaneLayoutTopology) -> [MountedTab<Payload>] {
        let keepAlive = model.policy.keepAlive
        // 只有 `.activeGroupOnly` 需要知道活动组。另外两档不读：body 一读 `activeGroupID`，点进
        // 另一组（什么都没改）就让整个区域 body 重求一遍 —— 重摊几何、重建每个组外壳与面板宿主
        // 的值。面板的活动态由 `ActivePaneGateDriver` 单独观察。
        let activeGroupID = keepAlive == .activeGroupOnly ? model.resolvedActiveGroupID : nil
        return topology.paneIDs.flatMap { paneID -> [MountedTab<Payload>] in
            guard let group = model.groups[paneID], !group.tabs.isEmpty else { return [] }
            if keepAlive == .activeGroupOnly && paneID != activeGroupID { return [] }
            let insets = bodyInsets(for: topology.outerEdgesByPaneID[paneID] ?? .all)
            // 落点区的分区判定用**整个组**的坐标系，面板内的位置要补回这段偏移。
            let locationOffset = CGSize(width: insets.leading, height: insets.top)
            return group.tabs.enumerated().compactMap { idx, tab in
                let isFront = idx == group.activeIndex
                if keepAlive != .allTabs && !isFront { return nil }
                return MountedTab(tab: tab, groupID: paneID, isFront: isFront,
                                  locationOffset: locationOffset)
            }
        }
    }
}

// MARK: - 布局容器（把 `model.root` 观察隔离在自定义 `Layout` 这一层）

/// 布局阶段回写给分隔条的轴长表：无 SwiftUI 观察依赖，线程安全、零每帧字典分配。
final class UPaneLayoutMetrics: Sendable {
    private let lengths = OSAllocatedUnfairLock(initialState: [UUID: CGFloat]())

    func update(from splitters: [SplitterFrame]) {
        lengths.withLock { dict in
            dict.removeAll(keepingCapacity: true)
            for s in splitters {
                dict[s.splitID] = s.totalLength
            }
        }
    }

    func totalLength(for splitID: UUID) -> CGFloat {
        lengths.withLock { $0[splitID] ?? 0 }
    }
}

private enum UPaneLayoutRole: Equatable, Sendable {
    case groupChrome(UUID)
    case contentHost(groupID: UUID)
    case wellChrome(UUID)
    case focusRing(UUID)
    case dropOverlay(UUID)
    case splitter(UUID)
}

private struct UPaneLayoutRoleKey: LayoutValueKey {
    static let defaultValue: UPaneLayoutRole? = nil
}

/// 唯一为几何布局读 `model.root` 的薄容器。`content` 是上层 `UPaneGroupArea` 已建好的值，
/// `model.setFraction` 仅使这一层失效并重跑 `UPaneTreeLayout.placeSubviews`，不重求任何
/// 组外壳、面板内容、标签 chip 或分隔条的 `body`。
private struct UPaneLayoutContainer<Payload, Content: View>: View {
    let model: UPaneGroupsModel<Payload>
    let stripHeight: CGFloat
    let drawsWells: Bool
    let layoutMetrics: UPaneLayoutMetrics
    let content: Content

    init(model: UPaneGroupsModel<Payload>,
         stripHeight: CGFloat,
         drawsWells: Bool,
         layoutMetrics: UPaneLayoutMetrics,
         @ViewBuilder content: () -> Content) {
        self.model = model
        self.stripHeight = stripHeight
        self.drawsWells = drawsWells
        self.layoutMetrics = layoutMetrics
        self.content = content()
    }

    var body: some View {
        UPaneTreeLayout(
            root: model.root,
            stripHeight: stripHeight,
            drawsWells: drawsWells,
            layoutMetrics: layoutMetrics
        ) {
            content
        }
    }
}

/// 把扁平四层子视图按 `LayoutNode.frames(in:)` 摆进各自矩形的自定义 `Layout`。
/// 窗口缩放与分隔条实时拖动只跑这里的 `placeSubviews`，完全绕过 SwiftUI 视图 body 重求。
private struct UPaneTreeLayout: Layout {
    let root: LayoutNode
    let stripHeight: CGFloat
    let drawsWells: Bool
    let layoutMetrics: UPaneLayoutMetrics

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let localBounds = CGRect(origin: .zero, size: bounds.size)
        let layout = root.frames(in: localBounds)
        layoutMetrics.update(from: layout.splitters)

        for subview in subviews {
            guard let role = subview[UPaneLayoutRoleKey.self] else {
                subview.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(bounds.size))
                continue
            }
            let targetRect: CGRect?
            switch role {
            case .groupChrome(let paneID), .focusRing(let paneID), .dropOverlay(let paneID):
                targetRect = paneRect(for: paneID, in: layout.panes)
            case .contentHost(let groupID):
                targetRect = paneRect(for: groupID, in: layout.panes).map { pane in
                    if drawsWells {
                        let insets = UPaneGroupGeometry.wellInsets(
                            paneRect: pane, areaSize: bounds.size, stripHeight: stripHeight)
                        return UPaneGroupGeometry.rect(pane, insetBy: insets)
                    } else {
                        return UPaneGroupGeometry.contentRect(in: pane, stripHeight: stripHeight)
                    }
                }
            case .wellChrome(let paneID):
                targetRect = paneRect(for: paneID, in: layout.panes).map { pane in
                    let insets = UPaneGroupGeometry.wellInsets(
                        paneRect: pane, areaSize: bounds.size, stripHeight: stripHeight)
                    return UPaneGroupGeometry.rect(pane, insetBy: insets)
                }
            case .splitter(let splitID):
                targetRect = splitterRect(for: splitID, in: layout.splitters)
            }

            if let rect = targetRect {
                subview.place(
                    at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: rect.width, height: rect.height))
            } else {
                subview.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: 0, height: 0))
            }
        }
    }

    private func paneRect(for paneID: UUID, in panes: [PaneFrame]) -> CGRect? {
        for pane in panes where pane.paneID == paneID {
            return pane.rect
        }
        return nil
    }

    private func splitterRect(for splitID: UUID, in splitters: [SplitterFrame]) -> CGRect? {
        for splitter in splitters where splitter.splitID == splitID {
            return splitter.rect
        }
        return nil
    }
}

// MARK: - 便捷初始化器（没有 accessory / 右键菜单时）

extension UPaneGroupArea where StripAccessory == EmptyView, TabMenu == EmptyView {
    public init(
        model: UPaneGroupsModel<Payload>,
        dragType: UTType,
        stripHeight: CGFloat = 38,
        showsSplitButton: Bool = true,
        showsActiveGroupRing: Bool = false,
        splitButtonDirection: UPaneSplitButtonDirection = .horizontal,
        splitButtonIcon: UPaneTabIcon = .glyph(.tabSplitRight),
        descriptor: @escaping (UPaneTab<Payload>) -> UPaneTabDescriptor,
        @ViewBuilder content: @escaping (UPaneTab<Payload>, _ isFront: Bool) -> Content,
        @ViewBuilder emptyGroup: @escaping (_ groupID: UUID) -> EmptyGroup,
        onRequestClose: @escaping (UPaneTab<Payload>) -> Void,
        foreignDropTypes: [UTType] = [],
        onForeignDrop: @escaping (_ providers: [NSItemProvider], _ groupID: UUID, _ zone: PaneDropZone) -> Bool = { _, _, _ in false },
        onActiveTabChanged: ((UUID) -> Void)? = nil
    ) {
        self.init(model: model, dragType: dragType, stripHeight: stripHeight,
                  showsSplitButton: showsSplitButton, showsActiveGroupRing: showsActiveGroupRing,
                  splitButtonDirection: splitButtonDirection,
                  splitButtonIcon: splitButtonIcon, descriptor: descriptor, content: content, emptyGroup: emptyGroup,
                  onRequestClose: onRequestClose,
                  stripAccessory: { _ in EmptyView() }, tabMenu: { _ in EmptyView() },
                  foreignDropTypes: foreignDropTypes, onForeignDrop: onForeignDrop,
                  onActiveTabChanged: onActiveTabChanged)
    }
}

extension UPaneGroupArea where TabMenu == EmptyView {
    public init(
        model: UPaneGroupsModel<Payload>,
        dragType: UTType,
        stripHeight: CGFloat = 38,
        showsSplitButton: Bool = true,
        showsActiveGroupRing: Bool = false,
        splitButtonDirection: UPaneSplitButtonDirection = .horizontal,
        splitButtonIcon: UPaneTabIcon = .glyph(.tabSplitRight),
        descriptor: @escaping (UPaneTab<Payload>) -> UPaneTabDescriptor,
        @ViewBuilder content: @escaping (UPaneTab<Payload>, _ isFront: Bool) -> Content,
        @ViewBuilder emptyGroup: @escaping (_ groupID: UUID) -> EmptyGroup,
        onRequestClose: @escaping (UPaneTab<Payload>) -> Void,
        @ViewBuilder stripAccessory: @escaping (_ groupID: UUID) -> StripAccessory,
        foreignDropTypes: [UTType] = [],
        onForeignDrop: @escaping (_ providers: [NSItemProvider], _ groupID: UUID, _ zone: PaneDropZone) -> Bool = { _, _, _ in false },
        onActiveTabChanged: ((UUID) -> Void)? = nil
    ) {
        self.init(model: model, dragType: dragType, stripHeight: stripHeight,
                  showsSplitButton: showsSplitButton, showsActiveGroupRing: showsActiveGroupRing,
                  splitButtonDirection: splitButtonDirection,
                  splitButtonIcon: splitButtonIcon, descriptor: descriptor, content: content, emptyGroup: emptyGroup,
                  onRequestClose: onRequestClose,
                  stripAccessory: stripAccessory, tabMenu: { _ in EmptyView() },
                  foreignDropTypes: foreignDropTypes, onForeignDrop: onForeignDrop,
                  onActiveTabChanged: onActiveTabChanged)
    }
}

extension UPaneGroupArea where StripAccessory == EmptyView {
    public init(
        model: UPaneGroupsModel<Payload>,
        dragType: UTType,
        stripHeight: CGFloat = 38,
        showsSplitButton: Bool = true,
        showsActiveGroupRing: Bool = false,
        splitButtonDirection: UPaneSplitButtonDirection = .horizontal,
        splitButtonIcon: UPaneTabIcon = .glyph(.tabSplitRight),
        descriptor: @escaping (UPaneTab<Payload>) -> UPaneTabDescriptor,
        @ViewBuilder content: @escaping (UPaneTab<Payload>, _ isFront: Bool) -> Content,
        @ViewBuilder emptyGroup: @escaping (_ groupID: UUID) -> EmptyGroup,
        onRequestClose: @escaping (UPaneTab<Payload>) -> Void,
        @ViewBuilder tabMenu: @escaping (UPaneTab<Payload>) -> TabMenu,
        foreignDropTypes: [UTType] = [],
        onForeignDrop: @escaping (_ providers: [NSItemProvider], _ groupID: UUID, _ zone: PaneDropZone) -> Bool = { _, _, _ in false },
        onActiveTabChanged: ((UUID) -> Void)? = nil
    ) {
        self.init(model: model, dragType: dragType, stripHeight: stripHeight,
                  showsSplitButton: showsSplitButton, showsActiveGroupRing: showsActiveGroupRing,
                  splitButtonDirection: splitButtonDirection,
                  splitButtonIcon: splitButtonIcon, descriptor: descriptor, content: content, emptyGroup: emptyGroup,
                  onRequestClose: onRequestClose,
                  stripAccessory: { _ in EmptyView() }, tabMenu: tabMenu,
                  foreignDropTypes: foreignDropTypes, onForeignDrop: onForeignDrop,
                  onActiveTabChanged: onActiveTabChanged)
    }
}

// MARK: - 已挂载的面板

/// 一个已挂载的面板：标签、它当前所属的组、该占的内容矩形。
///
/// **文档解析要在区域这一层做完、往下传值。** 组件不替 app 做这件事（载荷无约束，
/// 它也做不了），但 app 必须做：把 `[tabID: 文档]` 在 `UPaneGroupArea` **之上**
/// 算好、捕获进 `content` 闭包，而不是让每个面板自己在 body 里扫那个
/// `@Observable` 数组 —— uTable 实测「每挂一个数据网格多 60ms，开/关任意标签都
/// 要付」。
struct MountedTab<Payload>: Identifiable {
    let tab: UPaneTab<Payload>
    let groupID: UUID
    let isFront: Bool
    /// 面板矩形相对组矩形的偏移（投放分区判定换算用）。
    let locationOffset: CGSize
    var id: UUID { tab.id }
}

/// 承载一个标签的面板内容。保活语义：非前台标签留在树上，只是透明且不可命中 ——
/// 切标签是纯透明度翻转，不是重建。
private struct UPaneContentHost<Payload, Content: View>: View {
    let model: UPaneGroupsModel<Payload>
    let groupBox: UPaneGroupBox<Payload>
    let dragState: UPaneDragState
    let item: MountedTab<Payload>
    let dragType: UTType
    let foreignDropTypes: [UTType]
    let content: (UPaneTab<Payload>, Bool) -> Content
    let onForeignDrop: (_ providers: [NSItemProvider], _ groupID: UUID, _ zone: PaneDropZone) -> Bool

    /// 身份稳定的「本面板是不是活动面板」信号 —— 见 `ActivePaneGate`。
    @State private var gate = ActivePaneGate(isActive: false)

    var body: some View {
        content(item.tab, item.isFront)
            // `minWidth/minHeight: 0` 不能省：flexible frame 没有下限时会跟着内容的
            // 最小尺寸撑大，再被外层布局居中摆进面板矩形 ——
            // 内容一宽过面板就两侧一起溢出、盖到相邻编辑组上，而下面的 `.clipped()`
            // 裁的是撑大后的帧，拦不住。
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity,
                   alignment: .topLeading)
            .clipped()   // AppKit 内容不许画到自己的面板外面
            .opacity(item.isFront ? 1 : 0)
            .environment(\.activePaneGate, gate)
            // 活动态只由这个薄视图观察：宿主 body 不读 `activeGroupID`，切活动组时只有它重求，
            // 面板内容不动。以前宿主为了 `onChange` 自己读它，每次点进别的组都要把 app 的
            // `content` 对每个已挂载标签再调一遍（`testFocusingAnotherGroupDoesNotReinvokeContent`）。
            .background {
                ActivePaneGateDriver(groupBox: groupBox, isFront: item.isFront, gate: gate)
            }
            // 面板盖在组外壳上面，所以落点区得挂在这里一份（外壳那份只剩标签条与
            // 空组）。位置换算要补上标签条的高度：分区判定用的是**整个组**的坐标系。
            .appKitDrop(of: [dragType] + foreignDropTypes, delegate: UPaneGroupDropDelegate(
                targetID: item.groupID,
                dragState: dragState,
                dragType: dragType,
                foreignTypes: foreignDropTypes,
                locationOffset: item.locationOffset,
                onDrop: { sourceTab, zone in
                    model.moveTab(sourceTab, toGroup: item.groupID, zone: zone)
                },
                onForeignDrop: onForeignDrop))
            // 面板里任意一次按下都把它那一组变成活动组。SwiftUI 手势只覆盖得到
            // SwiftUI 内容：AppKit 子视图（NSTableView / NSTextView / 终端视图）
            // 自己吃掉 mouseDown，挂在祖先上的 SwiftUI 点击手势**永不触发**。
            // 用 NSEvent 旁观探针补上：不消费事件、对命中测试透明。
            .simultaneousGesture(TapGesture().onEnded { model.focusGroup(item.groupID) })
            // 同组的后台标签和前台标签矩形完全重合，必须按前台过滤，否则一次点击会被同组每个
            // 已挂载标签各响应一次。后台面板干脆不装监视器（`.allTabs` 下每次按下都要过一遍
            // 所有面板的监视器），闭包里的判断留作兜底。
            .onPointerDown(isEnabled: item.isFront) {
                if item.isFront { model.focusGroup(item.groupID) }
            }
            // 最外层：隐藏的标签既不该被点到，也不该抢落点。
            .allowsHitTesting(item.isFront)
            .accessibilityHidden(!item.isFront)
    }
}

/// 把「本面板是不是活动面板」写进 `ActivePaneGate`。**唯一**为面板观察本组活动态的地方：
/// 后台面板（`isFront == false`）短路不读 `groupBox.isActiveGroup`，切活动组时只有新旧两个
/// 活动组的前台面板驱动器重求，面板宿主与 app 的内容都不动。
private struct ActivePaneGateDriver<Payload>: View {
    let groupBox: UPaneGroupBox<Payload>
    let isFront: Bool
    let gate: ActivePaneGate

    var body: some View {
        let isActive = isFront && groupBox.isActiveGroup
        Color.clear
            .onChange(of: isActive, initial: true) { _, now in gate.isActive = now }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - 投放区高亮（独立观察 dragState）

/// 只画投放区高亮的薄视图。**唯一读 `UPaneDragState` 观察属性的地方** —— 拖拽
/// 期间失效重算的就只有它，组本体和里面的内容一概不动。
private struct PaneDropOverlay: View {
    let groupID: UUID
    let dragState: UPaneDragState

    var body: some View {
        let zone = paneDropHighlightZone(
            groupID: groupID,
            draggingTabID: dragState.draggingTabID,
            draggingSourceGroupID: dragState.draggingSourceGroupID,
            hover: dragState.hover)
        if let zone {
            PaneDropHighlight(zone: zone)
        }
    }
}

/// 活动组的 1.5px accent 焦点框。和 `PaneDropOverlay` 一样是**独立的薄视图**：
/// 只观察本组的 `isActiveGroup`，切活动组时只重算失焦与得焦两格，其余组与内容一概不动。
private struct PaneFocusRing<Payload>: View {
    let groupBox: UPaneGroupBox<Payload>

    var body: some View {
        let isActive = groupBox.isActiveGroup
        RoundedRectangle(cornerRadius: 6)
            .strokeBorder(isActive ? UD.accentLine : Color.clear, lineWidth: 1.5)
            .allowsHitTesting(false)
    }
}

// MARK: - 一个组的外壳（标签条 + 空态 + 组级落点区）

private struct UPaneGroupChrome<Payload, EmptyGroup: View, StripAccessory: View, TabMenu: View>: View {
    let model: UPaneGroupsModel<Payload>
    let groupBox: UPaneGroupBox<Payload>
    let dragState: UPaneDragState
    let groupID: UUID
    let dragType: UTType
    let foreignDropTypes: [UTType]
    let stripHeight: CGFloat
    let showsTabStrip: Bool
    let style: UPaneGroupStyle
    /// 正文（空态占位）相对组矩形的内缩；顶边即标签条高度。
    let bodyInsets: EdgeInsets
    let showsSplitButton: Bool
    let splitButtonDirection: UPaneSplitButtonDirection
    let splitButtonIcon: UPaneTabIcon
    let descriptor: (UPaneTab<Payload>) -> UPaneTabDescriptor
    let emptyGroup: (UUID) -> EmptyGroup
    let onRequestClose: (UPaneTab<Payload>) -> Void
    let stripAccessory: (UUID) -> StripAccessory
    let tabMenu: (UPaneTab<Payload>) -> TabMenu
    let onForeignDrop: (_ providers: [NSItemProvider], _ groupID: UUID, _ zone: PaneDropZone) -> Bool
    let onActiveTabChanged: ((UUID) -> Void)?

    private var group: UPaneGroup<Payload>? { groupBox.group }

    private var splitAllowed: Bool {
        guard let cap = model.policy.splitButtonMaxGroups else { return true }
        return model.groupCount < cap
    }

    var body: some View {
        let currentGroup = group
        VStack(spacing: 0) {
            if showsTabStrip { tabStrip(currentGroup) }
            // 内容由区域的扁平面板层画（见 `UPaneGroupArea.mountedTabs`），
            // 这里只剩空组占位和底色。
            Group {
                if currentGroup?.tabs.isEmpty ?? true {
                    emptyGroup(groupID)
                } else {
                    Color.clear
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .padding(.top, showsTabStrip ? 0 : bodyInsets.top)
            .padding(.leading, bodyInsets.leading)
            .padding(.trailing, bodyInsets.trailing)
            .padding(.bottom, bodyInsets.bottom)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .background(style.areaBackground)
        // 把本组当前尺寸实时写进共享拖拽状态，供投放代理的分区判定读取。
        // 不能让 delegate 捕获尺寸 —— 窗口 resize 后会变旧，见 `groupBounds`。
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
            dragState.groupBounds[groupID] = CGRect(origin: .zero, size: size)
        }
        .appKitDrop(of: [dragType] + foreignDropTypes, delegate: UPaneGroupDropDelegate(
            targetID: groupID,
            dragState: dragState,
            dragType: dragType,
            foreignTypes: foreignDropTypes,
            onDrop: { sourceTab, zone in
                model.moveTab(sourceTab, toGroup: groupID, zone: zone)
            },
            onForeignDrop: onForeignDrop))
        // 组内任意一次按下都把它变成活动组。simultaneous 保证标签 / 关闭 /
        // 内部按钮照常触发。
        .simultaneousGesture(TapGesture().onEnded { model.focusGroup(groupID) })
        // 按**前台标签的 id** 判「切了前台标签」，不按下标：关掉不是最后一枚的前台标签、预览标签
        // 原地顶替、把下标 0 的标签拖去别的组，前台都换了人而下标没变。反过来，拖着前台标签在
        // 本组里换位置只改下标、前台还是它，也不该当成切标签。
        .onChange(of: currentGroup?.activeTab?.id) { _, _ in
            if model.policy.releasesHiddenEditorFocusOnTabSwitch {
                UPaneFocusRelease.releaseHiddenEditorFocus()
            }
            onActiveTabChanged?(groupID)
        }
    }

    /// 标签条整条挂一个只做重排的落点区（见 `UPaneTabStripDropDelegate`）。chip
    /// 自己的重排代理在里层，先命中；落在 chip 之外的位置由它接住，不再漏给外层
    /// 组外壳的 5 分区判定。
    private func tabStrip(_ currentGroup: UPaneGroup<Payload>?) -> some View {
        tabStripContent(currentGroup)
            .contentShape(Rectangle())
            .appKitDrop(of: [dragType], delegate: UPaneTabStripDropDelegate(
                groupID: groupID,
                dragState: dragState,
                dragType: dragType,
                onDropAtEnd: { sourceTab in
                    model.moveTabToEnd(sourceTab, ofGroup: groupID)
                },
                onCommit: { sourceTab, slot in
                    model.moveTab(sourceTab, to: slot, inGroup: groupID)
                }))
    }

    @ViewBuilder
    private func tabStripContent(_ currentGroup: UPaneGroup<Payload>?) -> some View {
        switch style.kind {
        case .classic: classicTabStrip(currentGroup)
        case .card: cardTabStrip(currentGroup)
        }
    }

    private func chip(index idx: Int, tab: UPaneTab<Payload>, isFront: Bool) -> some View {
        UPaneGroupTabChip(
            groupBox: groupBox,
            isFront: isFront,
            tabID: tab.id,
            isTransient: tab.isTransient,
            customTitle: tab.customTitle,
            descriptor: { descriptor(tab) },
            tabMenu: { tabMenu(tab) },
            dragState: dragState,
            dragType: dragType,
            groupID: groupID,
            stripHeight: stripHeight,
            style: style,
            onActivate: { model.activateTab(groupID: groupID, index: idx) },
            onClose: { onRequestClose(tab) },
            tabs: { model.groups[groupID]?.tabs.map(\.id) ?? [] },
            onReorder: { source, target in model.reorderTab(source, before: target) },
            onCommit: { source, slot in model.moveTab(source, to: slot, inGroup: groupID) })
    }

    /// 标签条上的一排 chip。拖动排序时按落位实时重排（见 `UPaneTabRow`）。
    private func tabRow(currentGroup: UPaneGroup<Payload>?, spacing: CGFloat) -> some View {
        let tabs = currentGroup?.tabs ?? []
        let activeIndex = currentGroup?.activeIndex ?? -1
        return UPaneTabRow(tabIDs: tabs.map(\.id), groupID: groupID, dragState: dragState,
                           spacing: spacing) { id in
            if let idx = tabs.firstIndex(where: { $0.id == id }) {
                chip(index: idx, tab: tabs[idx], isFront: idx == activeIndex)
            }
        }
    }

    /// `.card`：标签条透出卡面；胶囊之间 2pt，左右内边距 8，右侧按钮 26×26 无竖线。
    /// 默认无底线，`stripDivider` 打开时在条内底部画 1pt 线（含在 `stripHeight` 里）。
    private func cardTabStrip(_ currentGroup: UPaneGroup<Payload>?) -> some View {
        HStack(spacing: 2) {
            ScrollView(.horizontal) {
                tabRow(currentGroup: currentGroup, spacing: 2)
                    .frame(height: stripHeight)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, alignment: .leading)

            stripAccessory(groupID)

            if (currentGroup?.tabs.isEmpty ?? true), model.groupCount > 1 {
                UPaneCardStripButton(accessibilityLabel: String(localized: "关闭空分组", bundle: ModuleBundle.bundle,
                                                                comment: "标签条右侧图标钮的辅助功能名字：收掉这个没有标签的分屏分组"),
                                     help: String(localized: "关闭这个空分组（⌘W）", bundle: ModuleBundle.bundle),
                                     action: { model.closeEmptyGroup(groupID: groupID) }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                }
            }

            if showsSplitButton, splitAllowed {
                UPaneCardStripButton(accessibilityLabel: String(localized: "拆分分组", bundle: ModuleBundle.bundle,
                                                                comment: "标签条右侧图标钮的辅助功能名字：在旁边开一个新的分屏分组"),
                                     help: String(localized: "拆分出一个新分组（⌘\\，或直接拖动标签到区域边缘）", bundle: ModuleBundle.bundle),
                                     action: { model.splitGroup(groupID, direction: resolvedSplitDirection()) }) {
                    UPaneTabIconView(icon: splitButtonIcon, size: 14)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: stripHeight)
        .overlay(alignment: .bottom) {
            if style.stripDivider {
                Rectangle().fill(UD.border).frame(height: 1)
            }
        }
    }

    private func classicTabStrip(_ currentGroup: UPaneGroup<Payload>?) -> some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal) {
                tabRow(currentGroup: currentGroup, spacing: 0)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, alignment: .leading)

            stripAccessory(groupID)

            // 空组（分屏按钮开出来的）没有标签可关 —— 给它一个显式的关闭入口，
            // 否则唯一的出路是拖个标签进来再关掉。
            if (currentGroup?.tabs.isEmpty ?? true), model.groupCount > 1 {
                Rectangle().fill(UD.border).frame(width: 1)
                Button { model.closeEmptyGroup(groupID: groupID) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(UD.text3)
                        .frame(width: 34, height: stripHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.udPlain)
                .udHelp(String(localized: "关闭这个空分组（⌘W）", bundle: ModuleBundle.bundle),
                        accessibilityName: String(localized: "关闭空分组", bundle: ModuleBundle.bundle,
                                                  comment: "标签条右侧图标钮的辅助功能名字：收掉这个没有标签的分屏分组"))
            }

            if showsSplitButton, splitAllowed {
                Rectangle().fill(UD.border).frame(width: 1)
                Button { model.splitGroup(groupID, direction: resolvedSplitDirection()) } label: {
                    UPaneTabIconView(icon: splitButtonIcon, size: 14)
                        .foregroundStyle(UD.text3)
                        .frame(width: 34, height: stripHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.udPlain)
                .udHelp(String(localized: "拆分出一个新分组（⌘\\，或直接拖动标签到区域边缘）", bundle: ModuleBundle.bundle),
                        accessibilityName: String(localized: "拆分分组", bundle: ModuleBundle.bundle,
                                                  comment: "标签条右侧图标钮的辅助功能名字：在旁边开一个新的分屏分组"))
            }
        }
        .frame(height: stripHeight)
        .background(UD.panel)
        .overlay(alignment: .bottom) {
            Rectangle().fill(UD.border).frame(height: 1)
        }
    }

    /// `.automatic` 要读组的当前尺寸。在**点击回调里**读 `groupBounds`（一个
    /// `@ObservationIgnored` 属性），既拿得到最新值，又不给 body 建依赖。
    private func resolvedSplitDirection() -> SplitDirection {
        switch splitButtonDirection {
        case .horizontal: return .horizontal
        case .vertical:   return .vertical
        case .automatic:
            let size = dragState.groupBounds[groupID]?.size ?? .zero
            return size.width >= size.height ? .horizontal : .vertical
        }
    }
}

/// 隔离组级焦点的标签包装：后台标签（`isFront == false`）短路不读 `groupBox.isActiveGroup`，
/// 切活动组时只有新旧两个组的前台 chip 重求，整排 `UPaneTabRow`、后台 chip 与第三组都不受牵连。
private struct UPaneGroupTabChip<Payload, TabMenu: View>: View {
    let groupBox: UPaneGroupBox<Payload>
    let isFront: Bool
    let tabID: UUID
    let isTransient: Bool
    let customTitle: String?
    let descriptor: () -> UPaneTabDescriptor
    let tabMenu: () -> TabMenu
    let dragState: UPaneDragState
    let dragType: UTType
    let groupID: UUID
    let stripHeight: CGFloat
    let style: UPaneGroupStyle
    let onActivate: () -> Void
    let onClose: () -> Void
    let tabs: @MainActor () -> [UUID]
    let onReorder: @MainActor @Sendable (_ source: UUID, _ target: UUID) -> Void
    let onCommit: @MainActor @Sendable (_ source: UUID, _ slot: UPaneReorderSlot) -> Void

    var body: some View {
        let activity: UPaneTabActivity = isFront
            ? (groupBox.isActiveGroup ? .active : .frontUnfocused)
            : .inactive
        UPaneTabChip(
            tabID: tabID,
            isTransient: isTransient,
            customTitle: customTitle,
            activity: activity,
            descriptor: descriptor,
            tabMenu: tabMenu,
            dragState: dragState,
            dragType: dragType,
            groupID: groupID,
            stripHeight: stripHeight,
            style: style,
            onActivate: onActivate,
            onClose: onClose,
            tabs: tabs,
            onReorder: onReorder,
            onCommit: onCommit)
    }
}

#endif
