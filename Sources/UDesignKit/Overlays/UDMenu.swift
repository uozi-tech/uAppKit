// AppKit 专属组件：iOS 目标（uTermMobile 只消费 Tokens 层）整文件跳过。
#if os(macOS)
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

    /// 所在 `.anchoredPanel` 给出的可用高度（锚点到屏幕可见区边缘）。
    @Environment(\.udPanelAvailableHeight) private var panelAvailableHeight
    /// 选项区内容 / 视口的实测高度：只用来决定滚动条显隐与「滚到选中项」，不参与定高
    /// （高度由 `UDPanelListStack` 在同一次布局里算好）。
    @State private var itemsHeight: CGFloat?
    @State private var viewportHeight: CGFloat?
    /// 已做过「滚到选中项」（只在首次判出溢出后做一次）。
    @State private var didInitialScroll = false
    /// 高亮行的键（鼠标悬停与 ↑ ↓ 共用）。
    @State private var highlighted: String?
    /// ↑ ↓ 移到的行：滚进可见区（鼠标悬停不滚）。
    @State private var keyboardTarget: String?

    /// 所在 `.anchoredPanel` 的导航键通道；不在面板里时为 nil，不接键盘。
    @Environment(\.udPanelKeyRouter) private var keyRouter
    @Environment(\.udMenuDismiss) private var dismiss

    public init(width: CGFloat = 200, head: String? = nil, maxHeight: CGFloat? = UDMenu.defaultMaxHeight, items: [UDMenuItem]) {
        self.width = width
        self.head = head
        self.maxHeight = maxHeight
        self.items = items
    }

    /// 行键：派生 id 重名（多条分隔线、同名项）时按出现次序区分，见 `UDStableID.keyed`。
    private var rows: [(key: String, item: UDMenuItem)] {
        UDStableID.keyed(items, id: \.id)
    }

    private var itemsStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.key) { row in
                let item = row.item
                if item.isDivider {
                    Rectangle()
                        .fill(UD.border)
                        .frame(height: 1)
                        .padding(.horizontal, 2)
                        .padding(.vertical, 4)
                } else {
                    UDMenuItemRow(item: item, highlighted: highlighted == row.key) { inside in
                        if inside {
                            highlighted = row.key
                        } else if highlighted == row.key {
                            highlighted = nil
                        }
                    }
                    .id(row.key)
                }
            }
        }
    }

    /// 内容比视口高（两者都量到之后才判）。
    private var overflows: Bool {
        guard let itemsHeight, let viewportHeight else { return false }
        return itemsHeight > viewportHeight + 0.5
    }

    /// 选项区：恒套 ScrollView，高度由外层 `UDPanelListStack` 定成
    /// `min(内容高, maxHeight, 面板可用高 − 标题 − 外框)`——同一次布局里算出，面板一呈现就是最终高度。
    private var scrollingItems: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                itemsStack
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { measured in
                        // 只喂滚动条显隐 / 首滚，不参与定高；仍落到下一拍，避免在布局中途写状态。
                        guard itemsHeight.map({ abs($0 - measured) > 0.5 }) ?? true else { return }
                        DispatchQueue.main.async { itemsHeight = measured }
                    }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { measured in
                guard viewportHeight.map({ abs($0 - measured) > 0.5 }) ?? true else { return }
                DispatchQueue.main.async { viewportHeight = measured }
            }
            .scrollIndicators(overflows ? .automatic : .never)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: overflows) {
                // 当前选中项不在首屏时滚到可见（长模型列表里选中的是第 30 个，展开直接看到它）。
                guard overflows, !didInitialScroll,
                      let active = rows.first(where: { $0.item.active || $0.item.checked })?.key else { return }
                didInitialScroll = true
                DispatchQueue.main.async { proxy.scrollTo(active, anchor: .center) }
            }
            .onChange(of: keyboardTarget) {
                guard let keyboardTarget else { return }
                proxy.scrollTo(keyboardTarget)
            }
        }
    }

    /// ↑ ↓ ↩。返回 false = 不要这个键（没有可点的项、↩ 时没有高亮），事件原样放行。
    func handle(_ key: UDPanelNavigationKey) -> Bool {
        let navigable = rows.filter { !$0.item.isDivider && $0.item.action != nil }
        guard !navigable.isEmpty else { return false }
        switch key {
        case .confirm:
            guard let highlighted, let action = navigable.first(where: { $0.key == highlighted })?.item.action
            else { return false }
            action()
            dismiss()
            return true
        case .up, .down:
            let next = UDMenuHighlight.next(key == .down ? .down : .up,
                                            in: navigable.map(\.key),
                                            current: highlighted,
                                            selected: navigable.first { $0.item.active }?.key)
            highlighted = next
            keyboardTarget = next
            return true
        }
    }

    public var body: some View {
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

            if maxHeight == nil && panelAvailableHeight == nil {
                itemsStack
            } else {
                scrollingItems.udPanelList()
            }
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
        .background {
            if let keyRouter {
                UDPanelKeyBridge(router: keyRouter, handler: handle)
            }
        }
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

/// 把 `UDMenu` 的键处理登记到面板的通道上。走平台视图是为了每次宿主重新求值都拿到最新的处理者
/// （闭包里的 `items` / `action` 是那一次求值的），菜单离开视图树时撤掉。
private struct UDPanelKeyBridge: NSViewRepresentable {
    let router: UDPanelKeyRouter
    let handler: (UDPanelNavigationKey) -> Bool

    /// 跟着「在不在窗口里」登记 / 撤销：宿主视图被拿掉时 SwiftUI 不一定马上 dismantle。
    final class BridgeView: NSView {
        weak var router: UDPanelKeyRouter?
        var handler: ((UDPanelNavigationKey) -> Bool)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            sync()
        }

        func sync() {
            guard let router else { return }
            if window != nil, let handler {
                router.register(self, handler: handler)
            } else {
                router.unregister(self)
            }
        }
    }

    func makeNSView(context: Context) -> BridgeView { BridgeView() }

    func updateNSView(_ view: BridgeView, context: Context) {
        if let old = view.router, old !== router { old.unregister(view) }
        view.router = router
        view.handler = handler
        view.sync()
    }

    static func dismantleNSView(_ view: BridgeView, coordinator: ()) {
        view.router?.unregister(view)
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

/// 单条菜单行（高亮由 `UDMenu` 管，鼠标悬停经 `onHover` 报上去）。`item.action` 非 nil 时整行可点（功能菜单）；
/// 为 nil 时为纯展示（Gallery）。
private struct UDMenuItemRow: View {
    let item: UDMenuItem
    /// 高亮（鼠标悬停或 ↑ ↓ 移到这里），由 `UDMenu` 统一管。
    let highlighted: Bool
    let onHover: (Bool) -> Void
    /// 由 `UDDropdown` 注入：选中后收起浮层。独立 `UDMenu` 时为 no-op。
    @Environment(\.udMenuDismiss) private var dismiss

    public var body: some View {
        if let action = item.action {
            Button(action: { action(); dismiss() }) { rowBody }
                .buttonStyle(.udPlain)
                .accessibilityAddTraits(isMarked ? .isSelected : [])
        } else {
            rowBody
                .accessibilityAddTraits(isMarked ? .isSelected : [])
        }
    }

    /// 选中 / 勾选：读屏念「已选」，尾部对勾只是它的视觉表达。
    private var isMarked: Bool { item.active || item.checked }

    private var rowBody: some View {
        HStack(spacing: 8) {
            if let dotColor = item.dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
            } else if let systemImage = item.systemImage {
                Image(systemName: systemImage)
                    .font(UD.font(12.5))
                    .foregroundStyle(foreground)
                    .frame(width: 14)
            }

            Text(item.label)
                .font(UD.font(12.5))
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity, alignment: .leading)

            if item.active || item.checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(UD.accentInk)
                    .accessibilityHidden(true)
            } else if let kbd = item.kbd {
                Text(UFormat.shortcut(kbd))
                    .font(UD.mono(10))
                    .foregroundStyle(UD.text4)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 9)
        .background {
            RoundedRectangle(cornerRadius: UD.Radius.sm)
                .fill(background)
        }
        .contentShape(RoundedRectangle(cornerRadius: UD.Radius.sm))
        .onHover(perform: onHover)
    }

    private var foreground: Color {
        if item.danger { return UD.danger }
        // v2「驾驶舱」样式：激活行文字与图标同用 accent 色。
        return item.active || item.checked ? UD.accent : UD.text2
    }

    /// hover 行底。提成常量而非在 body 里现调 `UD.dyn`——理由见 `UD.dyn` 的注释。
    private static let hoverBg = UD.dyn(.white(0.05), .black(0.05))

    private var background: Color {
        switch UDMenuRowFill(active: item.active, hovered: highlighted) {
        case .selected: UD.rowSelected
        case .hover: Self.hoverBg
        case .none: .clear
        }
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
            UDMenuItem(label: "claude-sonnet", dotColor: UD.accent, active: true),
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
