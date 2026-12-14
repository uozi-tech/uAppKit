// AppKit 专属组件：iOS 目标（uTermMobile 只消费 Tokens 层）整文件跳过。
#if os(macOS)
import AppKit
import SwiftUI

/// `UDModelPicker` 的一项：某个分组（provider）下的一个模型。
public struct UDModelPickerItem: Identifiable, Hashable, Sendable {
    /// 全局唯一（通常是 `分组 id + 模型 id`）。
    public let id: String
    public let groupID: String
    public let title: String
    /// 行尾的弱化说明（如「不在列表中」）。
    public let detail: String?

    public init(id: String, groupID: String, title: String, detail: String? = nil) {
        self.id = id
        self.groupID = groupID
        self.title = title
        self.detail = detail
    }
}

/// `UDModelPicker` 的一组：一个 provider 及其模型。
public struct UDModelPickerGroup: Identifiable, Sendable {
    public enum Status: Equatable, Sendable {
        case ready
        case loading
        /// 拉取失败；`items` 里仍可能有上次拉到的列表。
        case failed(String)
    }

    public let id: String
    public let title: String
    public let items: [UDModelPickerItem]
    public let status: Status

    public init(id: String, title: String, items: [UDModelPickerItem], status: Status = .ready) {
        self.id = id
        self.title = title
        self.items = items
        self.status = status
    }
}

/// `UDModelPicker` 底部的动作行（「管理模型…」等）。
public struct UDModelPickerAction: Identifiable {
    public let id: String
    let title: String
    let systemImage: String
    let action: () -> Void

    public init(id: String? = nil, title: String, systemImage: String, action: @escaping () -> Void) {
        self.id = id ?? title
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }
}

/// 可搜索、按分组列出的模型选择浮层（放进 `UDDropdown(becomesKey: true)` 的浮层里）。
///
/// 顶部搜索框按模型名或分组名过滤（分组名命中时整组列出）；↑↓ 移动高亮、↩ 选中、esc 关闭
/// （esc 由承载它的 `.anchoredPanel` 处理）。选中后经环境 `udMenuDismiss` 自动收起。
///
/// 纯展示组件：分组、状态、当前选择都由消费方给；不知道什么是 provider。
///
/// **性能**：模型列表由原生 `NSTableView` + 自绘可复用 cell 承载，整表仅挂一个 `NSTrackingArea`；
/// 过滤结果按 `(groups, query)` 记忆化，悬停与 ↑ ↓ 高亮完全留在 AppKit coordinator 内，
/// **零 SwiftUI `body` 失效、零重复过滤**。
public struct UDModelPicker: View {
    let groups: [UDModelPickerGroup]
    let selection: String?
    let width: CGFloat
    let placeholder: String
    let isRefreshing: Bool
    let onRefresh: (() -> Void)?
    let actions: [UDModelPickerAction]
    let onSelect: (UDModelPickerItem) -> Void

    @Environment(\.udMenuDismiss) private var dismiss
    @State private var query = ""
    @State private var controller = UDModelPickerController()

    /// 列表区上限（约 10 行）。
    public static let listMaxHeight: CGFloat = 340

    /// - Parameters:
    ///   - selection: 当前选中项的 `id`。
    ///   - onRefresh: 非 nil 时搜索框右侧出现刷新钮。
    ///   - actions: 列表下方的动作行（分隔线隔开）。
    public init(
        groups: [UDModelPickerGroup],
        selection: String?,
        width: CGFloat = 300,
        placeholder: String = String(localized: "搜索模型或服务商", bundle: ModuleBundle.bundle),
        isRefreshing: Bool = false,
        onRefresh: (() -> Void)? = nil,
        actions: [UDModelPickerAction] = [],
        onSelect: @escaping (UDModelPickerItem) -> Void
    ) {
        self.groups = groups
        self.selection = selection
        self.width = width
        self.placeholder = placeholder
        self.isRefreshing = isRefreshing
        self.onRefresh = onRefresh
        self.actions = actions
        self.onSelect = onSelect
    }

    // MARK: - 过滤

    /// 过滤后要显示的分组：搜索时只留有命中项的组；不搜时全部组都在（含加载中 / 出错的空组）。
    var visibleGroups: [UDModelPickerGroup] {
        UDModelPickerFilter.filter(groups, query: query)
    }

    // MARK: - 视图

    public var body: some View {
        let accent = AccentState.shared.selected
        let innerWidth = max(0, width - 8)
        let snapshot = controller.snapshot(groups: groups, query: query)
        // reserved 8 = 外层 .padding(4) 的上下两份；同一次布局里算出搜索框 + 列表 + 动作行总高。
        UDPanelListStack(spacing: 0, listMaxHeight: Self.listMaxHeight, reserved: 8) {
            header
            UDModelPickerNativeList(
                snapshot: snapshot,
                selection: selection,
                defaultWidth: innerWidth,
                accent: accent,
                controller: controller,
                onSelect: onSelect,
                dismiss: dismiss
            )
            .udPanelList()
            if !actions.isEmpty {
                actionsFooter
            }
        }
        .padding(4)
        .frame(width: width)
        .background { RoundedRectangle(cornerRadius: 9).fill(UD.overlay) }
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(UD.border, lineWidth: 1) }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .background { UDModelPickerKeyMonitor(onKey: controller.handleKey) }
    }

    private var header: some View {
        HStack(spacing: 6) {
            UDSearchField(text: $query, placeholder: placeholder, autoFocus: true,
                          showsHotkeyChip: false, showsFocusRing: false)
                .accessibilityLabel(placeholder)
            if let onRefresh {
                Button(action: onRefresh) {
                    // 刷新中图标自己转圈（同 `UDRefreshButton`），不换成另一个转圈控件。
                    UDSpinningIcon(isSpinning: isRefreshing,
                                   anchor: USymbolMetrics.rotationAnchor("arrow.clockwise") ?? .center) {
                        USymbol("arrow.clockwise", size: 12, box: 13)
                    }
                    .frame(width: 14, height: 14)
                }
                .buttonStyle(UDComposerGhostIconStyle())
                .allowsHitTesting(!isRefreshing)
                .udHelp(String(localized: "重新获取模型列表", bundle: ModuleBundle.bundle),
                        accessibilityName: String(localized: "刷新模型列表", bundle: ModuleBundle.bundle))
            }
        }
        .padding(.bottom, 4)
    }

    private var actionsFooter: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(UD.border).frame(height: 1)
                .padding(.horizontal, 6).padding(.vertical, 4)
            ForEach(actions) { action in
                UDModelPickerActionRow(action: action) {
                    dismiss()
                    action.action()
                }
            }
        }
    }
}

/// 过滤规则（单测守它）：不区分大小写、不区分变音符号的子串匹配（`localizedStandardContains`，
/// 同 Finder 搜索）；分组名命中则整组保留。
enum UDModelPickerFilter {
    static func filter(_ groups: [UDModelPickerGroup], query: String) -> [UDModelPickerGroup] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return groups }
        return groups.compactMap { group in
            if group.title.localizedStandardContains(needle) {
                return group.items.isEmpty ? nil : group
            }
            let hits = group.items.filter { $0.title.localizedStandardContains(needle) }
            return hits.isEmpty ? nil : UDModelPickerGroup(id: group.id, title: group.title,
                                                           items: hits, status: group.status)
        }
    }
}

// MARK: - 记忆化过滤与 AppKit 原生列表

struct UDModelPickerGroupHeaderData: Equatable {
    let id: String
    let title: String
    let isLoading: Bool
    let errorMessage: String?
    let showsEmptyPlaceholder: Bool
}

enum UDModelPickerNativeRow: Equatable {
    case empty(String)
    case groupHeader(UDModelPickerGroupHeaderData)
    case item(UDModelPickerItem)
}

/// 一次 `(groups, query)` 过滤的不可变快照：扁平行列表、可导航项表、O(1) 反查索引以及按宽缓存的行高。
/// 装成引用传给 `NSViewRepresentable`，避免 SwiftUI 对大数组做逐元素反射比较。
@MainActor
final class UDModelPickerSnapshot {
    let query: String
    let isSearching: Bool
    let rows: [UDModelPickerNativeRow]
    let navigableItems: [UDModelPickerItem]
    let rowIndexByItemID: [String: Int]
    let navigableIndexByItemID: [String: Int]

    private var cachedWidth: CGFloat?
    private var cachedHeights: [CGFloat] = []
    private var cachedTotalHeight: CGFloat = 0

    init(groups: [UDModelPickerGroup], query: String) {
        self.query = query
        let isSearching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.isSearching = isSearching

        let visibleGroups = UDModelPickerFilter.filter(groups, query: query)
        var rows: [UDModelPickerNativeRow] = []
        var navigableItems: [UDModelPickerItem] = []
        var rowIndexByItemID: [String: Int] = [:]
        var navigableIndexByItemID: [String: Int] = [:]

        if visibleGroups.isEmpty {
            let message = isSearching
                ? String(localized: "没有匹配「\(query)」的模型", bundle: ModuleBundle.bundle)
                : String(localized: "还没有配置模型服务", bundle: ModuleBundle.bundle)
            rows.append(.empty(message))
        } else {
            let estimatedItems = visibleGroups.reduce(0) { $0 + $1.items.count }
            rows.reserveCapacity(visibleGroups.count + estimatedItems)
            navigableItems.reserveCapacity(estimatedItems)
            rowIndexByItemID.reserveCapacity(estimatedItems)
            navigableIndexByItemID.reserveCapacity(estimatedItems)

            for group in visibleGroups {
                let errorMessage: String? = if case .failed(let message) = group.status, !isSearching {
                    message
                } else {
                    nil
                }
                let showsEmptyPlaceholder = errorMessage == nil && group.items.isEmpty && group.status == .ready
                rows.append(.groupHeader(UDModelPickerGroupHeaderData(
                    id: group.id,
                    title: group.title,
                    isLoading: group.status == .loading,
                    errorMessage: errorMessage,
                    showsEmptyPlaceholder: showsEmptyPlaceholder
                )))
                for item in group.items {
                    let rowIdx = rows.count
                    let navIdx = navigableItems.count
                    rows.append(.item(item))
                    navigableItems.append(item)
                    if rowIndexByItemID[item.id] == nil {
                        rowIndexByItemID[item.id] = rowIdx
                        navigableIndexByItemID[item.id] = navIdx
                    }
                }
            }
        }

        self.rows = rows
        self.navigableItems = navigableItems
        self.rowIndexByItemID = rowIndexByItemID
        self.navigableIndexByItemID = navigableIndexByItemID
    }

    func metrics(forWidth width: CGFloat) -> (heights: [CGFloat], total: CGFloat) {
        if let cachedWidth, abs(cachedWidth - width) < 0.5 {
            return (cachedHeights, cachedTotalHeight)
        }
        var heights: [CGFloat] = []
        heights.reserveCapacity(rows.count)
        var total: CGFloat = 0
        for row in rows {
            let h = UDModelPickerLayout.rowHeight(for: row, width: width)
            heights.append(h)
            total += h
        }
        cachedWidth = width
        cachedHeights = heights
        cachedTotalHeight = total
        return (heights, total)
    }
}

/// 持有过滤记忆化缓存与键盘桥接的控制器（**刻意不是 `@Observable`**）：
/// 悬停与 ↑ ↓ 不经 SwiftUI 状态，因此不会触发 `UDModelPicker.body` 重算。
@MainActor
final class UDModelPickerController {
    private var cachedGroups: [UDModelPickerGroup] = []
    private var cachedQuery: String = ""
    private var cachedSnapshot: UDModelPickerSnapshot?
    weak var listCoordinator: UDModelPickerNativeList.Coordinator?

    /// 过滤实际执行次数（供测试断言：悬停 / 键盘 / 刷新图标切换不重跑过滤）。
    private(set) var filterRunCount = 0

    func snapshot(groups: [UDModelPickerGroup], query: String) -> UDModelPickerSnapshot {
        if let cachedSnapshot, cachedQuery == query, Self.sameGroups(cachedGroups, groups) {
            return cachedSnapshot
        }
        filterRunCount += 1
        let snap = UDModelPickerSnapshot(groups: groups, query: query)
        cachedGroups = groups
        cachedQuery = query
        cachedSnapshot = snap
        return snap
    }

    func handleKey(_ key: UDModelPickerKeyMonitor.Key) -> Bool {
        listCoordinator?.handleKey(key) ?? false
    }

    private static func sameGroups(_ lhs: [UDModelPickerGroup], _ rhs: [UDModelPickerGroup]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) {
            if a.id != b.id || a.title != b.title || a.status != b.status || a.items != b.items {
                return false
            }
        }
        return true
    }
}

@MainActor
enum UDModelPickerLayout {
    static let horizontalPadding: CGFloat = 9
    static let itemVerticalPadding: CGFloat = 6
    static let itemSpacing: CGFloat = 8
    static let itemRowHeight: CGFloat = UDPanelNativeStyle.labelLineHeight + itemVerticalPadding * 2

    static let headerTopPadding: CGFloat = 8
    static let headerBottomPadding: CGFloat = 4
    static let headerLineSpacing: CGFloat = 3
    static let headerTitleSpacing: CGFloat = 6

    static let emptyVerticalPadding: CGFloat = 10

    static let checkmarkWidth: CGFloat = ceil(
        UDPanelNativeStyle.symbolSize("checkmark", pointSize: 11, weight: .semibold).width
    )
    static let loadingText = String(localized: "加载中…", bundle: ModuleBundle.bundle)
    static let emptyModelsText = String(localized: "没有可用模型", bundle: ModuleBundle.bundle)
    static let loadingTextWidth: CGFloat = UDPanelNativeStyle.textWidth(loadingText, font: UDPanelNativeStyle.loadingFont)

    static func rowHeight(for row: UDModelPickerNativeRow, width: CGFloat) -> CGFloat {
        switch row {
        case .item:
            return itemRowHeight
        case .groupHeader(let header):
            var height = headerTopPadding + UDPanelNativeStyle.groupTitleLineHeight + headerBottomPadding
            if let errorMessage = header.errorMessage {
                let textWidth = max(0, width - horizontalPadding * 2)
                let errorHeight = UDPanelNativeStyle.wrappedTextHeight(
                    errorMessage,
                    font: UDPanelNativeStyle.detailFont,
                    width: textWidth,
                    maxLines: 2
                )
                height += headerLineSpacing + errorHeight
            } else if header.showsEmptyPlaceholder {
                height += headerLineSpacing + UDPanelNativeStyle.detailLineHeight
            }
            return height
        case .empty(let message):
            let textWidth = max(0, width - horizontalPadding * 2)
            let textHeight = UDPanelNativeStyle.wrappedTextHeight(
                message,
                font: UDPanelNativeStyle.emptyFont,
                width: textWidth
            )
            return textHeight + emptyVerticalPadding * 2
        }
    }
}

struct UDModelPickerNativeList: NSViewRepresentable {
    let snapshot: UDModelPickerSnapshot
    let selection: String?
    let defaultWidth: CGFloat
    let accent: AccentColor
    let controller: UDModelPickerController
    let onSelect: (UDModelPickerItem) -> Void
    let dismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> UDPanelNativeScrollView {
        let coord = context.coordinator
        controller.listCoordinator = coord
        let scroll = coord.makeScrollView()
        coord.onSelect = onSelect
        coord.dismiss = dismiss
        coord.apply(snapshot: snapshot, selection: selection, width: defaultWidth, accent: accent)
        return scroll
    }

    func updateNSView(_ nsView: UDPanelNativeScrollView, context: Context) {
        let coord = context.coordinator
        controller.listCoordinator = coord
        coord.onSelect = onSelect
        coord.dismiss = dismiss
        coord.apply(snapshot: snapshot, selection: selection, width: defaultWidth, accent: accent)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: UDPanelNativeScrollView, context: Context) -> CGSize? {
        let width = proposal.width ?? defaultWidth
        let totalHeight = snapshot.metrics(forWidth: width).total
        return CGSize(width: width, height: proposal.height ?? totalHeight)
    }

    static func dismantleNSView(_ nsView: UDPanelNativeScrollView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private static let cellID = NSUserInterfaceItemIdentifier("UDesignKit.UDModelPicker.cell")

        var onSelect: (UDModelPickerItem) -> Void = { _ in }
        var dismiss: () -> Void = {}

        private var scrollView: UDPanelNativeScrollView?
        private var snapshot: UDModelPickerSnapshot?
        private var rowHeights: [CGFloat] = []
        private var totalHeight: CGFloat = 0
        private var appliedSelection: String?
        private var appliedQuery: String?
        private var appliedWidth: CGFloat = -1
        private var appliedAccent: AccentColor?
        private var didInitialScroll = false

        /// 当前高亮项 id（鼠标悬停与 ↑ ↓ 共用），不走 SwiftUI `@State`。
        private(set) var highlightedID: String?

        func makeScrollView() -> UDPanelNativeScrollView {
            if let scrollView { return scrollView }
            let scroll = UDPanelNativeScrollView(columnIdentifier: "UDesignKit.UDModelPicker.column")
            let table = scroll.tableView
            table.dataSource = self
            table.delegate = self
            table.rowHeight = UDModelPickerLayout.itemRowHeight
            table.onHoverRow = { [weak self] row in self?.handleHover(row: row) }
            table.onClickRow = { [weak self] row in self?.handleClick(row: row) }
            scroll.onLayoutReady = { [weak self] in self?.handleLayoutReady() }
            self.scrollView = scroll
            return scroll
        }

        func tearDown() {
            scrollView = nil
        }

        func apply(snapshot newSnapshot: UDModelPickerSnapshot, selection: String?, width: CGFloat, accent: AccentColor) {
            let isFirstApply = (snapshot == nil)
            let snapshotChanged = (snapshot !== newSnapshot)
            let queryChanged = !isFirstApply && appliedQuery != newSnapshot.query
            let selectionChanged = appliedSelection != selection
            let widthChanged = abs(appliedWidth - width) > 0.5
            let accentChanged = appliedAccent != nil && appliedAccent != accent

            let metrics = newSnapshot.metrics(forWidth: width)
            snapshot = newSnapshot
            rowHeights = metrics.heights
            totalHeight = metrics.total
            appliedSelection = selection
            appliedQuery = newSnapshot.query
            appliedWidth = width
            appliedAccent = accent

            let defaultHighlight = selection.flatMap { newSnapshot.rowIndexByItemID[$0] != nil ? $0 : nil }
                ?? newSnapshot.navigableItems.first?.id

            if isFirstApply {
                highlightedID = defaultHighlight
            } else if queryChanged {
                // 搜索时高亮第一条命中，回车就能选；清空搜索回到当前选择（若当前选择不在列表里则落首项）。
                highlightedID = newSnapshot.isSearching
                    ? newSnapshot.navigableItems.first?.id
                    : defaultHighlight
            } else if snapshotChanged {
                if let current = highlightedID, newSnapshot.rowIndexByItemID[current] == nil {
                    highlightedID = newSnapshot.isSearching
                        ? newSnapshot.navigableItems.first?.id
                        : defaultHighlight
                } else if highlightedID == nil {
                    highlightedID = newSnapshot.isSearching
                        ? newSnapshot.navigableItems.first?.id
                        : defaultHighlight
                }
            }

            guard let scrollView else { return }
            scrollView.updateColumnWidth(width)
            let table = scrollView.tableView

            if isFirstApply || snapshotChanged || widthChanged {
                table.reloadData()
            } else if selectionChanged || accentChanged {
                table.enumerateAvailableRowViews { rowView, index in
                    guard index >= 0, index < newSnapshot.rows.count else { return }
                    if let cell = rowView.view(atColumn: 0) as? UDModelPickerNativeCellView {
                        configure(cell, at: index)
                        if accentChanged { cell.needsDisplay = true }
                    }
                }
            }

            scrollView.updateOverflowState(totalContentHeight: totalHeight)
            if queryChanged {
                if let id = highlightedID, let rowIndex = newSnapshot.rowIndexByItemID[id] {
                    if newSnapshot.isSearching && rowIndex <= 1 {
                        scrollView.contentView.scroll(to: .zero)
                        scrollView.reflectScrolledClipView(scrollView.contentView)
                    } else {
                        table.scrollRowToVisible(rowIndex)
                    }
                } else if newSnapshot.isSearching {
                    scrollView.contentView.scroll(to: .zero)
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
            } else {
                performInitialScrollIfNeeded()
            }
        }

        private func handleLayoutReady() {
            guard let scrollView else { return }
            scrollView.updateOverflowState(totalContentHeight: totalHeight)
            performInitialScrollIfNeeded()
        }

        private func performInitialScrollIfNeeded() {
            guard !didInitialScroll, let scrollView, let snapshot, !snapshot.isSearching,
                  scrollView.bounds.height > 0.5 else { return }
            guard totalHeight > scrollView.bounds.height + 0.5 else { return }
            guard let selection = appliedSelection, let rowIndex = snapshot.rowIndexByItemID[selection] else {
                return
            }
            didInitialScroll = true
            scrollView.scrollRowToCenter(rowIndex)
        }

        private func handleHover(row: Int) {
            guard let snapshot, row >= 0, row < snapshot.rows.count else { return }
            // 与原行为一致：仅在鼠标移入模型项时更新高亮，离开不清空（保留回车确认目标）。
            guard case .item(let item) = snapshot.rows[row] else { return }
            setHighlightedID(item.id)
        }

        private func handleClick(row: Int) {
            guard let snapshot, row >= 0, row < snapshot.rows.count else { return }
            guard case .item(let item) = snapshot.rows[row] else { return }
            pick(item)
        }

        private func pick(_ item: UDModelPickerItem) {
            onSelect(item)
            dismiss()
        }

        func handleKey(_ key: UDModelPickerKeyMonitor.Key) -> Bool {
            guard let snapshot else { return false }
            let items = snapshot.navigableItems
            switch key {
            case .up, .down:
                guard !items.isEmpty else { return true }
                let current = highlightedID.flatMap { snapshot.navigableIndexByItemID[$0] }
                let next: Int
                switch (key, current) {
                case (.up, let i?):   next = max(i - 1, 0)
                case (.down, let i?): next = min(i + 1, items.count - 1)
                case (.up, nil):      next = items.count - 1
                default:              next = 0
                }
                let nextItem = items[next]
                setHighlightedID(nextItem.id)
                if let rowIndex = snapshot.rowIndexByItemID[nextItem.id] {
                    scrollView?.tableView.scrollRowToVisible(rowIndex)
                }
                return true
            case .enter:
                guard let id = highlightedID, let navIdx = snapshot.navigableIndexByItemID[id] else { return false }
                pick(items[navIdx])
                return true
            }
        }

        private func setHighlightedID(_ id: String?) {
            guard highlightedID != id else { return }
            let oldID = highlightedID
            highlightedID = id
            guard let snapshot, let table = scrollView?.tableView else { return }
            if let oldID, let oldRow = snapshot.rowIndexByItemID[oldID],
               let cell = table.view(atColumn: 0, row: oldRow, makeIfNecessary: false) as? UDModelPickerNativeCellView {
                cell.setHighlighted(false)
            }
            if let id, let newRow = snapshot.rowIndexByItemID[id],
               let cell = table.view(atColumn: 0, row: newRow, makeIfNecessary: false) as? UDModelPickerNativeCellView {
                cell.setHighlighted(true)
            }
        }

        private func configure(_ cell: UDModelPickerNativeCellView, at row: Int) {
            guard let snapshot, row < snapshot.rows.count else { return }
            let entry = snapshot.rows[row]
            switch entry {
            case .item(let item):
                cell.configure(row: entry, selected: item.id == appliedSelection, highlighted: item.id == highlightedID)
                cell.onPress = { [weak self] in self?.pick(item) }
            case .groupHeader, .empty:
                cell.configure(row: entry, selected: false, highlighted: false)
                cell.onPress = nil
            }
        }

        // MARK: NSTableViewDataSource / NSTableViewDelegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            snapshot?.rows.count ?? 0
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            row < rowHeights.count ? rowHeights[row] : UDModelPickerLayout.itemRowHeight
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            UDPanelNativeRowView.dequeue(in: tableView, owner: self)
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell = (tableView.makeView(withIdentifier: Self.cellID, owner: self) as? UDModelPickerNativeCellView)
                ?? {
                    let view = UDModelPickerNativeCellView()
                    view.identifier = Self.cellID
                    return view
                }()
            configure(cell, at: row)
            return cell
        }
    }
}

/// 模型选择器列表的自绘单元格（分组头 / 模型项 / 空状态共用，按需 `needsDisplay`）。
final class UDModelPickerNativeCellView: UDPanelNativeCellView {
    private var row: UDModelPickerNativeRow?
    private var selected = false
    private var highlighted = false
    var onPress: (() -> Void)?

    func configure(row: UDModelPickerNativeRow, selected: Bool, highlighted: Bool) {
        if self.row == row && self.selected == selected {
            setHighlighted(highlighted)
            return
        }
        self.row = row
        self.selected = selected
        self.highlighted = highlighted
        refreshAccessibilityAndTooltip()
        needsDisplay = true
    }

    func setHighlighted(_ value: Bool) {
        guard highlighted != value else { return }
        highlighted = value
        needsDisplay = true
    }

    private func refreshAccessibilityAndTooltip() {
        guard let row else {
            setAccessibilityElement(false)
            toolTip = nil
            return
        }
        switch row {
        case .item(let item):
            let name = item.detail.map { "\(item.title), \($0)" } ?? item.title
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(name)
            // 与 `.udHelp(item.title, accessibilityName: name)` 保持一致：名字和提示相同时清空 AXHelp。
            setAccessibilityHelp(name == item.title ? "" : item.title)
            setAccessibilitySelected(selected)
            setAccessibilityEnabled(true)
            toolTip = item.title
        case .groupHeader(let header):
            var parts = [header.title]
            if header.isLoading { parts.append(UDModelPickerLayout.loadingText) }
            if let error = header.errorMessage { parts.append(error) }
            else if header.showsEmptyPlaceholder { parts.append(UDModelPickerLayout.emptyModelsText) }
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel(parts.joined(separator: ", "))
            setAccessibilityHelp("")
            setAccessibilitySelected(false)
            setAccessibilityEnabled(true)
            toolTip = header.errorMessage
        case .empty(let message):
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel(message)
            setAccessibilityHelp("")
            setAccessibilitySelected(false)
            setAccessibilityEnabled(true)
            toolTip = nil
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        switch row {
        case .item(let item):
            drawItem(item)
        case .groupHeader(let header):
            drawGroupHeader(header)
        case .empty(let message):
            drawEmpty(message)
        }
    }

    private func drawItem(_ item: UDModelPickerItem) {
        if selected {
            NSColor(UD.rowSelected).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: UD.Radius.sm, yRadius: UD.Radius.sm).fill()
        } else if highlighted {
            UDPanelNativeStyle.hoverBackground.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: UD.Radius.sm, yRadius: UD.Radius.sm).fill()
        }

        let isRTL = userInterfaceLayoutDirection == .rightToLeft
        let textAlignment: NSTextAlignment = isRTL ? .right : .left
        let midY = bounds.midY
        let leadingInset = UDModelPickerLayout.horizontalPadding
        var trailingInset = UDModelPickerLayout.horizontalPadding

        func rectX(leading offset: CGFloat, width w: CGFloat) -> CGFloat {
            isRTL ? bounds.width - offset - w : offset
        }
        func rectX(trailing offset: CGFloat, width w: CGFloat) -> CGFloat {
            isRTL ? offset : bounds.width - offset - w
        }

        if selected {
            let cw = UDModelPickerLayout.checkmarkWidth
            let cx = rectX(trailing: trailingInset, width: cw)
            UDPanelNativeStyle.drawSymbol(
                "checkmark",
                pointSize: 11,
                weight: .semibold,
                color: NSColor(UD.accentInk),
                center: NSPoint(x: cx + cw / 2, y: midY)
            )
            trailingInset += cw + UDModelPickerLayout.itemSpacing
        }

        if let detail = item.detail, !detail.isEmpty {
            let dw = UDPanelNativeStyle.textWidth(detail, font: UDPanelNativeStyle.detailFont)
            let clampedDW = min(dw, max(0, (bounds.width - leadingInset - trailingInset) * 0.5))
            UDPanelNativeStyle.drawSingleLine(
                detail,
                font: UDPanelNativeStyle.detailFont,
                color: NSColor(UD.text4),
                x: rectX(trailing: trailingInset, width: clampedDW),
                width: clampedDW,
                centerY: midY,
                alignment: isRTL ? .left : .right
            )
            trailingInset += clampedDW + UDModelPickerLayout.itemSpacing
        }

        let titleWidth = max(0, bounds.width - leadingInset - trailingInset)
        let titleColor = NSColor(selected ? UD.accentInk : UD.text2)
        UDPanelNativeStyle.drawSingleLine(
            item.title,
            font: UDPanelNativeStyle.labelFont,
            color: titleColor,
            x: rectX(leading: leadingInset, width: titleWidth),
            width: titleWidth,
            centerY: midY,
            alignment: textAlignment,
            lineBreakMode: .byTruncatingMiddle
        )
    }

    private func drawGroupHeader(_ header: UDModelPickerGroupHeaderData) {
        let isRTL = userInterfaceLayoutDirection == .rightToLeft
        let textAlignment: NSTextAlignment = isRTL ? .right : .left
        let leadingInset = UDModelPickerLayout.horizontalPadding
        let titleLineH = UDPanelNativeStyle.groupTitleLineHeight
        let titleCenterY = UDModelPickerLayout.headerTopPadding + titleLineH / 2
        var trailingInset = UDModelPickerLayout.horizontalPadding

        func rectX(leading offset: CGFloat, width w: CGFloat) -> CGFloat {
            isRTL ? bounds.width - offset - w : offset
        }
        func rectX(trailing offset: CGFloat, width w: CGFloat) -> CGFloat {
            isRTL ? offset : bounds.width - offset - w
        }

        if header.isLoading {
            let lw = UDModelPickerLayout.loadingTextWidth
            UDPanelNativeStyle.drawSingleLine(
                UDModelPickerLayout.loadingText,
                font: UDPanelNativeStyle.loadingFont,
                color: NSColor(UD.text4),
                x: rectX(trailing: trailingInset, width: lw),
                width: lw,
                centerY: titleCenterY,
                alignment: isRTL ? .left : .right
            )
            trailingInset += lw + UDModelPickerLayout.headerTitleSpacing
        }

        let titleWidth = max(0, bounds.width - leadingInset - trailingInset)
        UDPanelNativeStyle.drawSingleLine(
            header.title,
            font: UDPanelNativeStyle.groupTitleFont,
            color: NSColor(UD.text4),
            x: rectX(leading: leadingInset, width: titleWidth),
            width: titleWidth,
            centerY: titleCenterY,
            alignment: textAlignment
        )

        let secondY = UDModelPickerLayout.headerTopPadding + titleLineH + UDModelPickerLayout.headerLineSpacing
        let fullWidth = max(0, bounds.width - UDModelPickerLayout.horizontalPadding * 2)
        if let errorMessage = header.errorMessage {
            let availH = max(0, bounds.height - secondY - UDModelPickerLayout.headerBottomPadding)
            UDPanelNativeStyle.drawWrapped(
                errorMessage,
                font: UDPanelNativeStyle.detailFont,
                color: NSColor(UD.danger),
                rect: NSRect(x: leadingInset, y: secondY, width: fullWidth, height: availH),
                alignment: textAlignment
            )
        } else if header.showsEmptyPlaceholder {
            UDPanelNativeStyle.drawSingleLine(
                UDModelPickerLayout.emptyModelsText,
                font: UDPanelNativeStyle.detailFont,
                color: NSColor(UD.text4),
                x: leadingInset,
                width: fullWidth,
                centerY: secondY + UDPanelNativeStyle.detailLineHeight / 2,
                alignment: textAlignment
            )
        }
    }

    private func drawEmpty(_ message: String) {
        let isRTL = userInterfaceLayoutDirection == .rightToLeft
        let x = UDModelPickerLayout.horizontalPadding
        let y = UDModelPickerLayout.emptyVerticalPadding
        UDPanelNativeStyle.drawWrapped(
            message,
            font: UDPanelNativeStyle.emptyFont,
            color: NSColor(UD.text3),
            rect: NSRect(
                x: x,
                y: y,
                width: max(0, bounds.width - x * 2),
                height: max(0, bounds.height - y * 2)
            ),
            alignment: isRTL ? .right : .left
        )
    }
}

private struct UDModelPickerActionRow: View {
    let action: UDModelPickerAction
    let onTap: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: action.systemImage)
                    .font(UD.font(12.5))
                    .frame(width: 14)
                Text(action.title)
                    .font(UD.font(12.5))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(UD.text2)
            .padding(.vertical, 7)
            .padding(.horizontal, 9)
            .background {
                RoundedRectangle(cornerRadius: UD.Radius.sm)
                    .fill(hovering ? UD.panelHover : .clear)
            }
            .contentShape(RoundedRectangle(cornerRadius: UD.Radius.sm))
        }
        .buttonStyle(.udPlain)
        .onHover { hovering = $0 }
    }
}

/// 浮层里的 ↑↓ / ↩：NSTextField 的 field editor 会先吃掉方向键，`.onKeyPress` 收不到，
/// 所以在本浮层窗口的 keyDown 上挂本地监听（只管发给本窗口的事件，输入法组字时放行）。
struct UDModelPickerKeyMonitor: NSViewRepresentable {
    enum Key { case up, down, enter }

    var onKey: (Key) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onKey = onKey
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onKey = onKey
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.uninstall()
    }

    final class MonitorView: NSView {
        var onKey: ((Key) -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            uninstall()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      event.modifierFlags.intersection([.command, .option, .control]).isEmpty
                else { return event }
                if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() {
                    return event
                }
                let key: Key?
                switch event.keyCode {
                case 126: key = .up
                case 125: key = .down
                case 36, 76: key = .enter
                default: key = nil
                }
                guard let key, self.onKey?(key) == true else { return event }
                return nil
            }
        }

        func uninstall() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        // NSView 只在主线程释放；deinit 本身是 nonisolated 的，直接调 uninstall() 会报
        // 「main actor-isolated」。通常 dismantleNSView / 离开窗口时已经卸掉，这里兜底。
        deinit { MainActor.assumeIsolated { uninstall() } }
    }
}

// MARK: - 输入区工具栏上的两枚下拉

/// Agent 输入区的模型下拉：幽灵触发器（模型名）+ `UDModelPicker` 浮层。uTerm / uTable 共用，
/// 两边长得一样、键盘行为一样。`onOpen` 在浮层出现时调一次（消费方借机刷新过期的列表）。
public struct UDComposerModelMenu: View {
    let label: String
    let help: String
    let maxLabelWidth: CGFloat
    let groups: [UDModelPickerGroup]
    let selection: String?
    let isRefreshing: Bool
    let onOpen: () -> Void
    let onRefresh: (() -> Void)?
    let actions: [UDModelPickerAction]
    let onSelect: (UDModelPickerItem) -> Void

    public init(label: String, help: String, maxLabelWidth: CGFloat = 190,
                groups: [UDModelPickerGroup], selection: String?, isRefreshing: Bool = false,
                onOpen: @escaping () -> Void = {}, onRefresh: (() -> Void)? = nil,
                actions: [UDModelPickerAction] = [],
                onSelect: @escaping (UDModelPickerItem) -> Void) {
        self.label = label
        self.help = help
        self.maxLabelWidth = maxLabelWidth
        self.groups = groups
        self.selection = selection
        self.isRefreshing = isRefreshing
        self.onOpen = onOpen
        self.onRefresh = onRefresh
        self.actions = actions
        self.onSelect = onSelect
    }

    public var body: some View {
        // becomesKey：浮层里有搜索框，要拿键盘焦点。
        UDDropdown(anchor: .leading, becomesKey: true) { open in
            UDComposerGhostLabel(open: open) {
                Text(label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: maxLabelWidth)
            }
        } content: {
            UDModelPicker(groups: groups, selection: selection, isRefreshing: isRefreshing,
                          onRefresh: onRefresh, actions: actions, onSelect: onSelect)
                .onAppear(perform: onOpen)
        }
        .fixedSize()
        .help(help)
        .accessibilityLabel(String(localized: "模型", bundle: ModuleBundle.bundle, comment: "模型选择器的读屏标签"))
        .accessibilityValue(label)
    }
}

/// 思考深度的一档。`id == nil` 表示「默认」（不带任何参数，交给模型）。
public struct UDEffortOption: Identifiable, Hashable, Sendable {
    public let value: String?
    public let label: String
    public var id: String { value ?? "" }

    public init(value: String?, label: String) {
        self.value = value
        self.label = label
    }
}

/// Agent 输入区的思考深度下拉：脑图标 + 当前档位。`compact` 只留图标（窄面板）。
public struct UDComposerEffortMenu: View {
    let options: [UDEffortOption]
    let selection: String?
    let compact: Bool
    let onSelect: (String?) -> Void

    public init(options: [UDEffortOption], selection: String?, compact: Bool = false,
                onSelect: @escaping (String?) -> Void) {
        self.options = options
        self.selection = selection
        self.compact = compact
        self.onSelect = onSelect
    }

    private var current: UDEffortOption? {
        options.first { $0.value == selection }
    }

    private var defaultEffortLabel: String { String(localized: "默认", bundle: ModuleBundle.bundle, comment: "思考深度：交给模型的默认档") }

    /// 当前档位；默认档不写字，只亮一个弱化的图标。
    private var isDefault: Bool { selection == nil }

    public var body: some View {
        UDDropdown(anchor: .leading) { open in
            UDComposerGhostLabel(open: open, showsChevron: !compact) {
                Image(systemName: "brain")
                    .font(.system(size: 11.5))
                    .foregroundStyle(isDefault ? UD.text3 : UD.aiAccent)
                if !compact, let current, !isDefault {
                    Text(current.label).lineLimit(1)
                }
            }
        } content: {
            UDMenu(width: 168, head: String(localized: "思考深度", bundle: ModuleBundle.bundle), maxHeight: nil, items: options.map { option in
                UDMenuItem(label: option.label, active: option.value == selection,
                           action: { onSelect(option.value) })
            })
        }
        .fixedSize()
        .help(String(localized: "思考深度：\(current?.label ?? defaultEffortLabel)", bundle: ModuleBundle.bundle))
        .accessibilityLabel(String(localized: "思考深度", bundle: ModuleBundle.bundle))
        .accessibilityValue(current?.label ?? defaultEffortLabel)
    }
}

// MARK: - Preview

#Preview {
    UDModelPicker(
        groups: [
            UDModelPickerGroup(id: "a", title: "Anthropic", items: [
                UDModelPickerItem(id: "a/opus", groupID: "a", title: "claude-opus-4-7"),
                UDModelPickerItem(id: "a/haiku", groupID: "a", title: "claude-haiku-4-5"),
            ]),
            UDModelPickerGroup(id: "d", title: "DeepSeek", items: [], status: .loading),
            UDModelPickerGroup(id: "o", title: "OpenAI", items: [
                UDModelPickerItem(id: "o/gpt", groupID: "o", title: "gpt-5", detail: "不在列表中"),
            ], status: .failed("认证失败，请检查 API Key")),
        ],
        selection: "a/opus",
        onRefresh: {},
        actions: [UDModelPickerAction(title: "管理模型…", systemImage: "slider.horizontal.3") {}],
        onSelect: { _ in })
        .padding(32)
        .background(UD.bg)
}
#endif
