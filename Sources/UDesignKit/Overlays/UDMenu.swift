// AppKit 专属组件：iOS 目标（uTermMobile 只消费 Tokens 层）整文件跳过。
#if os(macOS)
import AppKit
import SwiftUI

/// uTerm DesignKit 实体浮层菜单 —— 下拉 / 上下文菜单 / 列表（设计稿 `Components.html` Menu）。
///
/// 纯展示组件：只读 `UD` token + 普通值输入，不依赖任何 domain model。
/// **实底，无模糊**（背景 `UD.overlay`），与 popover/玻璃面区分。选中态（`active`）用
/// `UD.rowSelected` 实底 + 尾部对勾；勾选态（`checked`，开关类、可以同时勾好几项）只有对勾、不铺底；
/// hover 用白/黑 5% 叠加，其余透明。
///
/// **键盘**：在 `.anchoredPanel`（`UDDropdown`）里时 ↑ ↓ 移动高亮、↩ 触发高亮项并收起（ESC 由面板收起）。
/// 高亮和鼠标悬停是同一个：鼠标移到哪行，下一次 ↓ 就从哪行往下走。没有高亮时第一下落在当前选中项
/// （`active`）上，没有选中项就是第一项（↑ 是最后一项）；分隔线和纯展示项（无 `action`）跳过。
///
/// **性能**：行列表由原生 `NSTableView` + 自绘可复用 cell 承载，整表仅挂一个 `NSTrackingArea`；
/// 悬停与 ↑ ↓ 高亮完全留在 AppKit coordinator 内，只重绘前后两行，**零 SwiftUI `body` 失效**。
public struct UDMenu: View {
    /// 菜单宽度。
    let width: CGFloat
    /// 可选分组标题（全大写小标签）。
    let head: String?
    /// 菜单项（含分隔线）。
    let items: [UDMenuItem]
    /// 选项区最大高度：项过多时超出即内部纵向滚动（`head` 保持置顶不滚）。
    /// 默认 `defaultMaxHeight`；nil = 不设固定上限（在 `.anchoredPanel` 里仍受屏幕可用高度约束）。
    let maxHeight: CGFloat?

    /// 选项区默认最大高度（约 11 行）。数据驱动的列表（模型、库、编码……）长度不可控，
    /// 不限高会一路伸出屏幕、底部的项点不到，所以默认就限高内滚。
    public static let defaultMaxHeight: CGFloat = 360

    /// 所在 `.anchoredPanel` 的导航键通道；不在面板里时为 nil，不接键盘。
    @Environment(\.udPanelKeyRouter) private var keyRouter
    @Environment(\.udMenuDismiss) private var dismiss

    public init(width: CGFloat = 200, head: String? = nil, maxHeight: CGFloat? = UDMenu.defaultMaxHeight, items: [UDMenuItem]) {
        self.width = width
        self.head = head
        self.maxHeight = maxHeight
        self.items = items
    }

    public var body: some View {
        let accent = AccentState.shared.selected
        let innerWidth = max(0, width - 8)
        // reserved 8 = 外层 .padding(4) 的上下两份。
        UDPanelListStack(spacing: 0, listMaxHeight: maxHeight ?? .greatestFiniteMagnitude, reserved: 8) {
            if let head {
                Text(head.uppercased())
                    .font(UD.font(10.5))
                    .foregroundStyle(UD.text4)
                    .padding(.top, 4)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            UDMenuNativeList(
                payload: UDMenuPayload(items: items),
                defaultWidth: innerWidth,
                accent: accent,
                keyRouter: keyRouter,
                dismiss: dismiss
            )
            .udPanelList()
        }
        .padding(4)
        .frame(width: width)
        .background {
            RoundedRectangle(cornerRadius: 9)
                .fill(UD.overlay)
        }
        .overlay {
            // 浮层细发丝边：单层 UD.border（白 7% / 黑 10%），无内高光。
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(UD.border, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        // 落影由承载它的 `.anchoredPanel` 统一提供（见 UDDropdown）；此处不再自带，避免双重阴影。
    }
}

/// ↑ ↓ 时高亮落到哪一行（单测守它）。不绕回：到头再按停在头上。
nonisolated enum UDMenuHighlight {
    enum Direction { case up, down }

    /// - Parameters:
    ///   - keys: 可导航行的键，按显示次序。
    ///   - current: 当前高亮；nil 或已不在列表里时，第一下落在 `selected`，没有就落在首（↓）/ 尾（↑）。
    static func next(_ direction: Direction, in keys: [String], current: String?, selected: String?) -> String? {
        guard !keys.isEmpty else { return nil }
        guard let current, let index = keys.firstIndex(of: current) else {
            if let selected, keys.contains(selected) { return selected }
            return direction == .down ? keys.first : keys.last
        }
        let moved = direction == .down ? min(index + 1, keys.count - 1) : max(index - 1, 0)
        return keys[moved]
    }
}

/// 选项点击后收起承载 `UDMenu` 的浮层。`UDDropdown` 会把 `.anchoredPanel` 的 dismiss
/// 经此环境注入到每个选项行；`UDMenu` 独立使用（不在下拉里）时默认 no-op。
private struct UDMenuDismissKey: EnvironmentKey {
    nonisolated(unsafe) static let defaultValue: () -> Void = {}
}
public extension EnvironmentValues {
    var udMenuDismiss: () -> Void {
        get { self[UDMenuDismissKey.self] }
        set { self[UDMenuDismissKey.self] = newValue }
    }
}

/// 菜单行底色取哪一种。只有 `active` 铺选中底；`checked` 只打对勾，和没勾的一样只在 hover 时有底
/// ——一列连着勾上的项铺满选中底会糊成一大块。
nonisolated enum UDMenuRowFill: Equatable {
    case selected, hover, none

    init(active: Bool, hovered: Bool) {
        self = active ? .selected : hovered ? .hover : .none
    }
}

// MARK: - AppKit 原生列表

/// 单条菜单行的纯展示投影（可比，供 cell 跳过无效重绘）。
struct UDMenuRowVisual: Equatable {
    let label: String
    let systemImage: String?
    let dotColor: Color?
    let shortcut: String?
    let active: Bool
    let checked: Bool
    let danger: Bool
    let isDivider: Bool
    let isInteractive: Bool

    init(_ item: UDMenuItem) {
        self.label = item.label
        self.systemImage = item.systemImage
        self.dotColor = item.dotColor
        self.shortcut = item.kbd.map { UFormat.shortcut($0) }
        self.active = item.active
        self.checked = item.checked
        self.danger = item.danger
        self.isDivider = item.isDivider
        self.isInteractive = item.action != nil
    }
}

struct UDMenuRowEntry {
    let key: String
    let visual: UDMenuRowVisual
    let action: (() -> Void)?
}

/// 把行数组包成引用传给 `NSViewRepresentable`，避免 SwiftUI 对大数组做逐元素反射比较，
/// 同时缓存同一布局拍内按宽度算出的行高。
@MainActor
final class UDMenuPayload {
    let rows: [UDMenuRowEntry]
    private var cachedWidth: CGFloat?
    private var cachedHeights: [CGFloat] = []
    private var cachedTotalHeight: CGFloat = 0

    init(items: [UDMenuItem]) {
        self.rows = UDStableID.keyed(items, id: \.id).map { entry in
            UDMenuRowEntry(key: entry.key, visual: UDMenuRowVisual(entry.item), action: entry.item.action)
        }
    }

    func metrics(forWidth width: CGFloat) -> (heights: [CGFloat], total: CGFloat) {
        if let cachedWidth, abs(cachedWidth - width) < 0.5 {
            return (cachedHeights, cachedTotalHeight)
        }
        var heights: [CGFloat] = []
        heights.reserveCapacity(rows.count)
        var total: CGFloat = 0
        for row in rows {
            let h = UDMenuLayout.rowHeight(for: row.visual, width: width)
            heights.append(h)
            total += h
        }
        cachedWidth = width
        cachedHeights = heights
        cachedTotalHeight = total
        return (heights, total)
    }
}

@MainActor
enum UDMenuLayout {
    static let horizontalPadding: CGFloat = 9
    static let verticalPadding: CGFloat = 7
    static let spacing: CGFloat = 8
    static let dotSize: CGFloat = 6
    static let iconSlotWidth: CGFloat = 14
    static let dividerHeight: CGFloat = 9
    static let singleLineItemHeight: CGFloat = UDPanelNativeStyle.labelLineHeight + verticalPadding * 2
    static let checkmarkWidth: CGFloat = ceil(
        UDPanelNativeStyle.symbolSize("checkmark", pointSize: 11, weight: .semibold).width
    )

    static func rowHeight(for visual: UDMenuRowVisual, width: CGFloat) -> CGFloat {
        if visual.isDivider { return dividerHeight }
        var leading: CGFloat = 0
        if visual.dotColor != nil {
            leading = dotSize + spacing
        } else if visual.systemImage != nil {
            leading = iconSlotWidth + spacing
        }
        var trailing: CGFloat = 0
        if visual.active || visual.checked {
            trailing = checkmarkWidth + spacing
        } else if let shortcut = visual.shortcut, !shortcut.isEmpty {
            trailing = UDPanelNativeStyle.textWidth(shortcut, font: UDPanelNativeStyle.shortcutFont) + spacing
        }
        let labelWidth = max(0, width - horizontalPadding * 2 - leading - trailing)
        let textHeight = UDPanelNativeStyle.wrappedTextHeight(
            visual.label,
            font: UDPanelNativeStyle.labelFont,
            width: labelWidth
        )
        return textHeight + verticalPadding * 2
    }
}

private struct UDMenuNativeList: NSViewRepresentable {
    let payload: UDMenuPayload
    let defaultWidth: CGFloat
    let accent: AccentColor
    let keyRouter: UDPanelKeyRouter?
    let dismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> UDPanelNativeScrollView {
        let coord = context.coordinator
        let scroll = coord.makeScrollView()
        coord.dismiss = dismiss
        coord.apply(payload: payload, width: defaultWidth, accent: accent)
        scroll.syncKeyRouter(keyRouter) { [weak coord] key in
            coord?.handleKey(key) ?? false
        }
        return scroll
    }

    func updateNSView(_ nsView: UDPanelNativeScrollView, context: Context) {
        let coord = context.coordinator
        coord.dismiss = dismiss
        coord.apply(payload: payload, width: defaultWidth, accent: accent)
        nsView.syncKeyRouter(keyRouter) { [weak coord] key in
            coord?.handleKey(key) ?? false
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: UDPanelNativeScrollView, context: Context) -> CGSize? {
        let width = proposal.width ?? defaultWidth
        let totalHeight = payload.metrics(forWidth: width).total
        return CGSize(width: width, height: proposal.height ?? totalHeight)
    }

    static func dismantleNSView(_ nsView: UDPanelNativeScrollView, coordinator: Coordinator) {
        nsView.unregisterKeyRouter()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private static let cellID = NSUserInterfaceItemIdentifier("UDesignKit.UDMenu.cell")

        var dismiss: () -> Void = {}
        private var scrollView: UDPanelNativeScrollView?
        private var rows: [UDMenuRowEntry] = []
        private var rowHeights: [CGFloat] = []
        private var totalHeight: CGFloat = 0
        private var rowIndexByKey: [String: Int] = [:]
        private var navigableKeys: [String] = []
        private var firstActiveNavigableKey: String?
        private var appliedWidth: CGFloat = -1
        private var appliedAccent: AccentColor?
        private var didInitialScroll = false

        /// 当前高亮行键（鼠标悬停与 ↑ ↓ 共用），不走 SwiftUI `@State`。
        private(set) var highlightedKey: String?

        func makeScrollView() -> UDPanelNativeScrollView {
            if let scrollView { return scrollView }
            let scroll = UDPanelNativeScrollView(columnIdentifier: "UDesignKit.UDMenu.column")
            let table = scroll.tableView
            table.dataSource = self
            table.delegate = self
            table.rowHeight = UDMenuLayout.singleLineItemHeight
            table.onHoverRow = { [weak self] row in self?.handleHover(row: row) }
            table.onClickRow = { [weak self] row in self?.handleClick(row: row) }
            scroll.onLayoutReady = { [weak self] in self?.handleLayoutReady() }
            self.scrollView = scroll
            return scroll
        }

        func apply(payload: UDMenuPayload, width: CGFloat, accent: AccentColor) {
            let newRows = payload.rows
            let metrics = payload.metrics(forWidth: width)
            let widthChanged = abs(appliedWidth - width) > 0.5
            let accentChanged = appliedAccent != nil && appliedAccent != accent
            let structureChanged = widthChanged
                || rows.count != newRows.count
                || zip(rows, newRows).contains { $0.key != $1.key }
                || zip(rowHeights, metrics.heights).contains { abs($0 - $1) > 0.5 }

            let oldVisuals = rows.map(\.visual)
            rows = newRows
            rowHeights = metrics.heights
            totalHeight = metrics.total
            appliedWidth = width
            appliedAccent = accent

            rebuildIndices()

            if let key = highlightedKey, rowIndexByKey[key] == nil {
                highlightedKey = nil
            }

            guard let scrollView else { return }
            scrollView.updateColumnWidth(width)
            let table = scrollView.tableView

            if structureChanged {
                table.reloadData()
            } else {
                table.enumerateAvailableRowViews { rowView, index in
                    guard index >= 0, index < rows.count else { return }
                    let visualChanged = index >= oldVisuals.count || oldVisuals[index] != rows[index].visual
                    if visualChanged || accentChanged,
                       let cell = rowView.view(atColumn: 0) as? UDMenuNativeCellView {
                        configure(cell, at: index)
                        if accentChanged { cell.needsDisplay = true }
                    }
                }
            }
            scrollView.updateOverflowState(totalContentHeight: totalHeight)
            performInitialScrollIfNeeded()
        }

        private func rebuildIndices() {
            rowIndexByKey.removeAll(keepingCapacity: true)
            rowIndexByKey.reserveCapacity(rows.count)
            navigableKeys.removeAll(keepingCapacity: true)
            firstActiveNavigableKey = nil
            for (index, row) in rows.enumerated() {
                rowIndexByKey[row.key] = index
                if !row.visual.isDivider && row.action != nil {
                    navigableKeys.append(row.key)
                    if firstActiveNavigableKey == nil, row.visual.active {
                        firstActiveNavigableKey = row.key
                    }
                }
            }
        }

        private func handleLayoutReady() {
            guard let scrollView else { return }
            scrollView.updateOverflowState(totalContentHeight: totalHeight)
            performInitialScrollIfNeeded()
        }

        private func performInitialScrollIfNeeded() {
            guard !didInitialScroll, let scrollView, scrollView.bounds.height > 0.5 else { return }
            guard totalHeight > scrollView.bounds.height + 0.5 else { return }
            guard let activeIndex = rows.firstIndex(where: { !$0.visual.isDivider && ($0.visual.active || $0.visual.checked) }) else {
                return
            }
            didInitialScroll = true
            scrollView.scrollRowToCenter(activeIndex)
        }

        private func handleHover(row: Int) {
            guard row >= 0, row < rows.count, !rows[row].visual.isDivider else {
                setHighlightedKey(nil)
                return
            }
            setHighlightedKey(rows[row].key)
        }

        private func handleClick(row: Int) {
            guard row >= 0, row < rows.count else { return }
            let entry = rows[row]
            guard !entry.visual.isDivider, let action = entry.action else { return }
            action()
            dismiss()
        }

        func handleKey(_ key: UDPanelNavigationKey) -> Bool {
            guard !navigableKeys.isEmpty else { return false }
            switch key {
            case .confirm:
                guard let highlightedKey,
                      let index = rowIndexByKey[highlightedKey],
                      let action = rows[index].action
                else { return false }
                action()
                dismiss()
                return true
            case .up, .down:
                let next = UDMenuHighlight.next(
                    key == .down ? .down : .up,
                    in: navigableKeys,
                    current: highlightedKey,
                    selected: firstActiveNavigableKey
                )
                setHighlightedKey(next)
                if let next, let index = rowIndexByKey[next] {
                    scrollView?.tableView.scrollRowToVisible(index)
                }
                return true
            }
        }

        private func setHighlightedKey(_ key: String?) {
            guard highlightedKey != key else { return }
            let oldKey = highlightedKey
            highlightedKey = key
            guard let table = scrollView?.tableView else { return }
            if let oldKey, let oldIndex = rowIndexByKey[oldKey],
               let cell = table.view(atColumn: 0, row: oldIndex, makeIfNecessary: false) as? UDMenuNativeCellView {
                cell.setHighlighted(false)
            }
            if let key, let newIndex = rowIndexByKey[key],
               let cell = table.view(atColumn: 0, row: newIndex, makeIfNecessary: false) as? UDMenuNativeCellView {
                cell.setHighlighted(true)
            }
        }

        private func configure(_ cell: UDMenuNativeCellView, at row: Int) {
            let entry = rows[row]
            cell.configure(visual: entry.visual, highlighted: entry.key == highlightedKey)
            cell.onPress = entry.action == nil ? nil : { [weak self, key = entry.key] in
                guard let self, let idx = self.rowIndexByKey[key], let action = self.rows[idx].action else { return }
                action()
                self.dismiss()
            }
        }

        // MARK: NSTableViewDataSource / NSTableViewDelegate

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            row < rowHeights.count ? rowHeights[row] : UDMenuLayout.singleLineItemHeight
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            UDPanelNativeRowView.dequeue(in: tableView, owner: self)
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell = (tableView.makeView(withIdentifier: Self.cellID, owner: self) as? UDMenuNativeCellView)
                ?? {
                    let view = UDMenuNativeCellView()
                    view.identifier = Self.cellID
                    return view
                }()
            configure(cell, at: row)
            return cell
        }
    }
}

/// 单条菜单行的自绘视图：透明底、仅在内容 / 高亮 / 外观变更时 `needsDisplay`。
final class UDMenuNativeCellView: UDPanelNativeCellView {
    private var visual: UDMenuRowVisual?
    private var highlighted = false
    var onPress: (() -> Void)?

    func configure(visual: UDMenuRowVisual, highlighted: Bool) {
        if self.visual == visual {
            setHighlighted(highlighted)
            return
        }
        self.visual = visual
        self.highlighted = highlighted
        refreshAccessibility()
        needsDisplay = true
    }

    func setHighlighted(_ value: Bool) {
        guard highlighted != value else { return }
        highlighted = value
        needsDisplay = true
    }

    private func refreshAccessibility() {
        guard let visual else {
            setAccessibilityElement(false)
            return
        }
        if visual.isDivider {
            setAccessibilityElement(false)
            return
        }
        setAccessibilityElement(true)
        setAccessibilityRole(visual.isInteractive ? .button : .staticText)
        setAccessibilityLabel(visual.label)
        setAccessibilitySelected(visual.active || visual.checked)
        setAccessibilityEnabled(true)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let visual else { return }
        if visual.isDivider {
            NSColor(UD.border).setFill()
            NSRect(x: 2, y: 4, width: max(0, bounds.width - 4), height: 1).fill()
            return
        }

        switch UDMenuRowFill(active: visual.active, hovered: highlighted) {
        case .selected:
            NSColor(UD.rowSelected).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: UD.Radius.sm, yRadius: UD.Radius.sm).fill()
        case .hover:
            UDPanelNativeStyle.hoverBackground.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: UD.Radius.sm, yRadius: UD.Radius.sm).fill()
        case .none:
            break
        }

        let foreground: NSColor = if visual.danger {
            NSColor(UD.danger)
        } else if visual.active || visual.checked {
            NSColor(UD.accentInk)
        } else {
            NSColor(UD.text2)
        }

        let isRTL = userInterfaceLayoutDirection == .rightToLeft
        let midY = bounds.midY
        var leadingInset = UDMenuLayout.horizontalPadding
        var trailingInset = UDMenuLayout.horizontalPadding

        func rectX(leading offset: CGFloat, width w: CGFloat) -> CGFloat {
            isRTL ? bounds.width - offset - w : offset
        }
        func rectX(trailing offset: CGFloat, width w: CGFloat) -> CGFloat {
            isRTL ? offset : bounds.width - offset - w
        }

        if let dotColor = visual.dotColor {
            NSColor(dotColor).setFill()
            let r = UDMenuLayout.dotSize
            let dotX = rectX(leading: leadingInset, width: r)
            NSBezierPath(ovalIn: NSRect(x: dotX, y: midY - r / 2, width: r, height: r)).fill()
            leadingInset += r + UDMenuLayout.spacing
        } else if let systemImage = visual.systemImage {
            let slotX = rectX(leading: leadingInset, width: UDMenuLayout.iconSlotWidth)
            UDPanelNativeStyle.drawSymbol(
                systemImage,
                pointSize: 12.5,
                weight: .regular,
                color: foreground,
                center: NSPoint(x: slotX + UDMenuLayout.iconSlotWidth / 2, y: midY)
            )
            leadingInset += UDMenuLayout.iconSlotWidth + UDMenuLayout.spacing
        }

        if visual.active || visual.checked {
            let cw = UDMenuLayout.checkmarkWidth
            let cx = rectX(trailing: trailingInset, width: cw)
            UDPanelNativeStyle.drawSymbol(
                "checkmark",
                pointSize: 11,
                weight: .semibold,
                color: NSColor(UD.accentInk),
                center: NSPoint(x: cx + cw / 2, y: midY)
            )
            trailingInset += cw + UDMenuLayout.spacing
        } else if let shortcut = visual.shortcut, !shortcut.isEmpty {
            let kw = UDPanelNativeStyle.textWidth(shortcut, font: UDPanelNativeStyle.shortcutFont)
            UDPanelNativeStyle.drawSingleLine(
                shortcut,
                font: UDPanelNativeStyle.shortcutFont,
                color: NSColor(UD.text4),
                x: rectX(trailing: trailingInset, width: kw),
                width: kw,
                centerY: midY,
                alignment: isRTL ? .left : .right
            )
            trailingInset += kw + UDMenuLayout.spacing
        }

        let labelWidth = max(0, bounds.width - leadingInset - trailingInset)
        let labelX = rectX(leading: leadingInset, width: labelWidth)
        let textAlignment: NSTextAlignment = isRTL ? .right : .left
        if bounds.height <= UDMenuLayout.singleLineItemHeight + 0.5 {
            UDPanelNativeStyle.drawSingleLine(
                visual.label,
                font: UDPanelNativeStyle.labelFont,
                color: foreground,
                x: labelX,
                width: labelWidth,
                centerY: midY,
                alignment: textAlignment
            )
        } else {
            UDPanelNativeStyle.drawWrapped(
                visual.label,
                font: UDPanelNativeStyle.labelFont,
                color: foreground,
                rect: NSRect(
                    x: labelX,
                    y: UDMenuLayout.verticalPadding,
                    width: labelWidth,
                    height: max(0, bounds.height - UDMenuLayout.verticalPadding * 2)
                ),
                alignment: textAlignment
            )
        }
    }
}

/// uTerm DesignKit 菜单项模型 —— `UDMenu` 的数据载体。
///
/// `isDivider == true` 时只渲染一条分隔线，其余字段忽略；用 `.divider()` 构造。
///
/// **身份稳定**：`id` 由 `key`（缺省取 `label`）确定性派生，调用方在 `body` 里每次现造的同一项
/// 得到同一个 `id`——行的 hover 态、按到一半的点击都不会因宿主重新求值而丢。标签会变（带计数、
/// 状态字）的项传一个固定的 `key`。分隔线与同名项的重名由 `UDMenu` 按出现次序区分。
public struct UDMenuItem: Identifiable {
    public let id: UUID
    /// 行标题。
    var label: String
    /// 前导 SF Symbol 名（与 `dotColor` 二选一，`dotColor` 优先）。
    var systemImage: String?
    /// 前导 6pt 圆点色（模型 / 状态指示）。
    var dotColor: Color?
    /// 尾部快捷键标签（`active` / `checked` 时被对勾取代）。
    var kbd: String?
    /// 选中态：实底 + 尾部对勾。单选列表里「当前这一项」用它。
    var active: Bool
    /// 勾选态：只有尾部对勾与强调色文字，不铺底。开关类、可以同时勾好几项的菜单用它。
    var checked: Bool
    /// 危险项：文本染 `UD.danger`。
    var danger: Bool
    /// 是否为分隔线。
    var isDivider: Bool
    /// 点击回调。非 nil 时整行变 `Button`（功能菜单）；nil 为纯展示（Gallery）。
    var action: (() -> Void)?

    /// - Parameter key: 行身份的键；nil 时用 `label`。
    public init(
        key: String? = nil,
        label: String,
        systemImage: String? = nil,
        dotColor: Color? = nil,
        kbd: String? = nil,
        active: Bool = false,
        checked: Bool = false,
        danger: Bool = false,
        isDivider: Bool = false,
        action: (() -> Void)? = nil
    ) {
        self.id = UDStableID.uuid(isDivider ? "ud.menu.divider" : "ud.menu.item:" + (key ?? label))
        self.label = label
        self.systemImage = systemImage
        self.dotColor = dotColor
        self.kbd = kbd
        self.active = active
        self.checked = checked
        self.danger = danger
        self.isDivider = isDivider
        self.action = action
    }

    /// 分隔线项。
    public static func divider() -> UDMenuItem {
        UDMenuItem(label: "", isDivider: true)
    }
}

#Preview {
    HStack(alignment: .top, spacing: 24) {
        // (a) 模型选择器
        UDMenu(width: 184, head: "模型", items: [
            UDMenuItem(label: "claude-sonnet", dotColor: UD.accentInk, active: true),
            UDMenuItem(label: "claude-opus", dotColor: UD.accentViolet),
            UDMenuItem(label: "claude-haiku", dotColor: UD.success),
        ])

        // (b) 上下文菜单
        UDMenu(items: [
            UDMenuItem(label: "在终端打开", systemImage: "terminal", kbd: "↩"),
            UDMenuItem(label: "复制路径", systemImage: "doc.on.doc", kbd: "⌘C"),
            UDMenuItem(label: "重命名", systemImage: "pencil"),
            .divider(),
            UDMenuItem(label: "删除", systemImage: "trash", kbd: "⌫", danger: true),
        ])
    }
    .padding(40)
    .background(UD.bg)
}
#endif
