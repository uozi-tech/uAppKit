#if os(macOS)
import AppKit

/// 锚定浮层的窗口部分：建无边框子面板、定位、跟随锚点、点外 / ESC 收起、转交 ↑ ↓ ↩。
///
/// 里面装什么由使用方给：SwiftUI 的 `.anchoredPanel` 装 `NSHostingView`，AppKit 的 `UDDropdownMenu` 装原生菜单。
/// 内容四周都要自带一圈 `inset` 的透明边放落影（窗口本身不画影子，免得双重背景）。
@MainActor
final class UDPanelHost {
    /// 落影四周的留白。落影是 `udShadow(.md)`（半径 12、下移 8）：要 2.5 倍半径再加下移量才淡完，
    /// 留少了阴影会在窗口下沿被切成一条直边，深色下看得出来。
    static let inset: CGFloat = 40
    /// 内容离屏幕可见区边缘至少留这么多。
    static let screenMargin: CGFloat = 8
    /// 下方空间不足这么高、而上方更宽裕时改为向上展开。
    static let minComfortHeight: CGFloat = 160

    weak var anchor: NSView?
    var gap: CGFloat = 6
    var alignment: UDPanelAlignment = .leading
    var becomesKey = false
    /// 点外面或按 ESC：请使用方收起（由使用方再调 `close()`）。
    var onRequestDismiss: (() -> Void)?
    /// 截下的 ↑ ↓ ↩ 交给面板内容（`UDMenu` 在里面登记）。
    let keyRouter = UDPanelKeyRouter()

    private(set) var panel: NSPanel?
    /// 本次呈现内容可用的最大高度（不含落影留白）；nil = 自然高度放得下。
    private(set) var availableHeight: CGFloat?
    /// 本次呈现是否向上展开。呈现期间固定，不随内容尺寸来回翻。
    private var opensUpward = false
    private var localMonitor: Any?

    var isPresented: Bool { panel != nil }

    /// - Parameter content: 按可用高度给出内容视图和尺寸（含四周留白）。先以 nil 调一次量自然高度，
    ///   放不下时再带上可用高度调第二次，长列表据此内滚，而不是伸出屏幕。
    func present(content: (CGFloat?) -> (view: NSView, size: NSSize)) {
        guard panel == nil, let anchor, let parent = anchor.window else { return }

        var (view, size) = content(nil)
        let natural = size.height - Self.inset * 2
        let space = availableSpace(anchor: anchor, parent: parent)
        opensUpward = natural > space.below
            && space.below < Self.minComfortHeight
            && space.above > space.below
        let available = max(opensUpward ? space.above : space.below, 0)
        availableHeight = natural > available ? available : nil
        if natural > available { (view, size) = content(available) }
        view.setFrameSize(size)

        let panel: NSPanel = becomesKey
            ? UDKeyableBorderlessPanel(contentRect: NSRect(origin: .zero, size: size),
                                       styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            : NSPanel(contentRect: NSRect(origin: .zero, size: size),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.appearance = anchor.effectiveAppearance
        panel.contentView = view
        self.panel = panel

        parent.addChildWindow(panel, ordered: .above)   // 随父窗口移动自动跟手
        reposition()
        panel.orderFront(nil)
        // 读屏：非 key 面板不会自己把 VoiceOver 的注意力带过来，提示一次布局变化、指向面板内容。
        NSAccessibility.post(element: panel, notification: .layoutChanged, userInfo: [.uiElements: [view]])
        if becomesKey {
            panel.makeKey()                 // 面板内输入框需要键盘焦点
            // 裸 NSHostingView 里 SwiftUI 的 @FocusState 不可靠（实测 firstResponder 停在窗口自身），
            // 直接在 AppKit 层找字段。下一拍执行——子视图要等首次布局才实体化。
            DispatchQueue.main.async { [weak self] in self?.focusFirstTextField() }
        }
        installMonitor()
    }

    func close() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        if let panel {
            // 面板里的输入框（搜索框）还在编辑时，收起会让字段编辑器 resign，AppKit 当场把攒着的拼写 /
            // 自动更正检查同步跑完，在主线程等 Default QoS 的 DataDetectors 扫描器（Xcode 报优先级反转）。
            // 面板马上销毁，这次检查没有意义：先清掉检查类型。字段编辑器属于本面板，随它一起丢掉。
            (panel.firstResponder as? NSTextView)?.enabledTextCheckingTypes = 0
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.close()
        }
        panel = nil
        availableHeight = nil
    }

    /// 内容尺寸变了（搜索过滤增删行等）：面板跟着改，贴锚那条边不动。`size` 不含留白。
    func contentSizeChanged(_ size: CGSize) {
        guard let panel else { return }
        let target = NSSize(width: size.width + Self.inset * 2, height: size.height + Self.inset * 2)
        guard abs(panel.frame.width - target.width) > 0.5 || abs(panel.frame.height - target.height) > 0.5 else { return }
        panel.setContentSize(target)
        reposition()
    }

    func reposition() {
        guard let anchor, let parent = anchor.window, let panel else { return }
        let onScreen = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let inset = Self.inset
        // 内容（面板内缩 inset）贴锚点下方、下移 gap；leading=内容左沿对齐锚点左沿，
        // trailing=内容右沿对齐锚点右沿。屏幕坐标 y 向上。
        let aligned: CGFloat = alignment == .leading
            ? onScreen.minX - inset
            : onScreen.maxX - panel.frame.width + inset
        // 锚点贴近屏幕左右边缘时（如靠右的 Agent 侧栏、笔记本小屏），对齐出来的位置会让
        // 内容伸出屏幕被裁掉 —— 横向推回可见区内。
        let x = UDAnchoredPanelPlacement.clampedX(aligned, panelWidth: panel.frame.width, inset: inset,
                                                  visible: screen(of: onScreen, parent: parent)?.visibleFrame,
                                                  margin: Self.screenMargin)
        // 向下：内容顶边贴锚点下沿；向上：内容底边贴锚点上沿。尺寸变化时对应边保持不动。
        let y: CGFloat = opensUpward
            ? onScreen.maxY + gap - inset
            : onScreen.minY - gap + inset - panel.frame.height
        let origin = NSPoint(x: x, y: y)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    private func screen(of rect: NSRect, parent: NSWindow) -> NSScreen? {
        NSScreen.screens.first { $0.frame.intersects(rect) } ?? parent.screen ?? NSScreen.main
    }

    /// 锚点下沿（含 gap）到屏幕可见区下沿、锚点上沿到可见区上沿的距离。
    private func availableSpace(anchor: NSView, parent: NSWindow) -> (below: CGFloat, above: CGFloat) {
        let onScreen = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        guard let visible = screen(of: onScreen, parent: parent)?.visibleFrame else {
            return (.greatestFiniteMagnitude, .greatestFiniteMagnitude)
        }
        return (onScreen.minY - gap - visible.minY - Self.screenMargin,
                visible.maxY - onScreen.maxY - gap - Self.screenMargin)
    }

    /// 深度优先找第一个可编辑的 NSTextField 并夺焦（搜索框自动聚焦）。
    private func focusFirstTextField() {
        guard let panel, let content = panel.contentView else { return }
        func findField(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(findField).first
        }
        if let field = findField(content) { panel.makeFirstResponder(field) }
    }

    private func installMonitor() {
        // 内容区点击放行（内容按钮触发后自行收起）；内容区外（含透明留白）/ ESC → 收起。
        // keyDown 里先看 ↑ ↓ ↩（交给内容里的处理者），再看 ESC。
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp, .keyDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if UDAnchoredPanelEvents.routeNavigation(event, panel: panel, anchor: self.anchor, router: self.keyRouter) {
                return nil
            }
            switch UDAnchoredPanelEvents.decide(event, panel: panel, anchor: self.anchor, inset: Self.inset) {
            case .pass:
                return event
            case .dismiss:
                self.onRequestDismiss?()
                return event
            case .dismissAndSwallow:
                self.onRequestDismiss?()
                return nil
            }
        }
    }
}

/// 无边框 NSWindow 默认 `canBecomeKey == false`——面板里放输入框（搜索框）时用本子类放行成 key，
/// `.nonactivatingPanel` 语义保留（成 key 不激活 app、不抢别家前台）。
private final class UDKeyableBorderlessPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
#endif
