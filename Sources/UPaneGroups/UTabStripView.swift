#if os(macOS)
import AppKit
import SwiftUI
import UDesignKit
import UniformTypeIdentifiers

/// 标签条的 AppKit 版，对应 SwiftUI 的 `UWindowTabStrip` 和编辑组顶上的那一条（同样的样子、同样的拖放规则）。
///
/// ```swift
/// let strip = UTabStripView(stripID: windowID, dragType: .appTab)
/// strip.descriptor = { [weak model] id in model?.descriptor(id) ?? .init(title: "") }
/// strip.onActivate = { model.activate($0) }
/// strip.onRequestClose = { model.requestClose($0) }
/// strip.onMove = { model.move($0, to: $1) }
/// observation = UDObservation { strip.show(model.tabs.map { .init(id: $0.id) }, activeTabID: model.activeID) }
/// ```
///
/// - 宽度贴内容，放不下时横向滚动、当前标签滚进可见区；后面紧跟的「＋」放在同一行里即可。
/// - 按下就切换；拖过几个点才算拖动。同一条里拖动时其他标签让位，松手回调 `onMove`；从别的标签条拖进来也回调
///   `onMove`，由调用方看 id 是不是自己的。跨窗口拖动要共用一份 `UPaneDragState`。
/// - `descriptor` 在每枚标签自己的观察里求值：一个标签的标题、脏标记变了只重画那一枚。
public final class UTabStripView: NSView {
    public struct Tab: Equatable, Sendable {
        public var id: UUID
        /// 覆盖 `descriptor` 给的标题。
        public var customTitle: String?
        /// 预览标签：标题用斜体。
        public var isTransient: Bool

        public init(id: UUID, customTitle: String? = nil, isTransient: Bool = false) {
            self.id = id
            self.customTitle = customTitle
            self.isTransient = isTransient
        }
    }

    public var descriptor: (UUID) -> UPaneTabDescriptor = { _ in UPaneTabDescriptor(title: "") } { didSet { chips.values.forEach { $0.reload() } } }
    public var onActivate: (UUID) -> Void = { _ in }
    /// 关闭**请求**：组件不自己关（调用方可能要先确认）。
    public var onRequestClose: (UUID) -> Void = { _ in }
    public var onMove: (_ tabID: UUID, _ slot: UPaneReorderSlot) -> Void = { _, _ in }
    /// 松手时：`accepted == false` 表示没有任何落点接住（浏览器的做法是拖出成新窗口）。
    public var onDragEnded: ((_ tabID: UUID, _ screenPoint: NSPoint, _ accepted: Bool) -> Void)?
    /// 右键菜单，每次弹出时现取。
    public var menuProvider: ((UUID) -> NSMenu?)?
    /// 这一条是不是当前活动的编辑组；不是时前台标签的图标、文字弱一档。
    public var isActiveGroup = true { didSet { if isActiveGroup != oldValue { applyActivity() } } }

    public private(set) var tabs: [Tab] = []
    public private(set) var activeTabID: UUID?

    let stripID: UUID
    let dragType: UTType
    let dragState: UPaneDragState
    let style: UPaneGroupStyle
    private let height: CGFloat
    private let scroll = NSScrollView()
    private let row = TabRowView()
    private(set) var chips: [UUID: UTabChipView] = [:]
    /// 每枚标签该在的位置。让位动画途中 `frame` 是中间值，判落位要用这个。
    private(set) var slots: [(id: UUID, frame: CGRect)] = []
    private var placeholder: UUID?
    private var scrollsToActive = false
    private var observation: UDObservation?

    private var spacing: CGFloat { style.kind == .card ? 2 : 0 }

    /// - Parameters:
    ///   - stripID: 这条标签条的身份（窗口 id 或编辑组 id），拖动时按它认「同一条里的排序」。
    ///   - dragType: 拖拽载荷的 UTType，app 声明（见 `UPaneTabDragPayload`）。
    ///   - style: 标题栏里用 `.titleBar`（默认），内容卡里用 `.card`，老样式用 `.classic`。
    public init(stripID: UUID, dragType: UTType, height: CGFloat = 38, style: UPaneGroupStyle = .titleBar, dragState: UPaneDragState = UPaneDragState()) {
        self.stripID = stripID
        self.dragType = dragType
        self.height = height
        self.style = style
        self.dragState = dragState
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = row
        addSubview(scroll)
        registerForDraggedTypes([NSPasteboard.PasteboardType(dragType.identifier)])
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        // 一行里先缩标签条：放不下时它自己能滚。
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        observation = UDObservation { [weak self] in
            guard let self else { return }
            _ = (dragState.reorderPreview, dragState.draggingTabID)
            arrange(animated: true)
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    // MARK: - 内容

    public func show(_ tabs: [Tab], activeTabID: UUID?) {
        let changedActive = activeTabID != self.activeTabID
        guard tabs != self.tabs || changedActive else { return }
        self.tabs = tabs
        self.activeTabID = activeTabID
        let ids = Set(tabs.map(\.id))
        for (id, chip) in chips where !ids.contains(id) {
            chip.removeFromSuperview()
            chips[id] = nil
        }
        for tab in tabs {
            if let chip = chips[tab.id] {
                chip.tab = tab
            } else {
                let chip = UTabChipView(tab, strip: self)
                chips[tab.id] = chip
                row.addSubview(chip)
            }
        }
        applyActivity()
        if changedActive { scrollsToActive = true }
        arrange(animated: false)
    }

    private func applyActivity() {
        for (id, chip) in chips { chip.activity = id != activeTabID ? .inactive : isActiveGroup ? .active : .frontUnfocused }
    }

    /// 标签的宽度变了（改了标题、出现脏标记）。
    func chipSizeChanged() { arrange(animated: false) }

    // MARK: - 排版

    public override var isFlipped: Bool { true }
    public override var intrinsicContentSize: NSSize { NSSize(width: slots.last?.frame.maxX ?? 0, height: height) }

    /// 按顺序（拖动排序时按显示的落位）摆好每一枚；被拖的那枚变成空槽、直接跳到新槽位，其余的滑过去让位。
    private func arrange(animated: Bool) {
        let arrangement = UPaneTabRow<EmptyView>.arrangement(tabIDs: tabs.map(\.id), groupID: stripID, dragState: dragState)
        let widthBefore = intrinsicContentSize.width
        var x: CGFloat = 0
        slots = arrangement.order.compactMap { id in
            guard let chip = chips[id] else { return nil }
            let frame = CGRect(x: x, y: 0, width: chip.naturalWidth, height: height)
            x = frame.maxX + spacing
            return (id, frame)
        }
        let animates = animated && window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let landed = placeholder.flatMap { $0 == arrangement.placeholder ? nil : chips[$0] }
        placeholder = arrangement.placeholder
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animates ? 0.22 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for (id, frame) in slots {
                guard let chip = chips[id] else { continue }
                chip.isPlaceholder = id == placeholder
                guard chip.frame != frame else { continue }
                if animates, id != placeholder, chip !== landed { chip.animator().frame = frame } else { chip.frame = frame }
            }
        }
        row.setFrameSize(NSSize(width: slots.last?.frame.maxX ?? 0, height: height))
        if intrinsicContentSize.width != widthBefore {
            invalidateIntrinsicContentSize()
            scrollsToActive = true
        }
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        scroll.frame = bounds
        guard scrollsToActive, bounds.width > 0 else { return }
        scrollsToActive = false
        if let frame = slots.first(where: { $0.id == activeTabID })?.frame { row.scrollToVisible(frame) }
    }

    // MARK: - 拖放

    private func tabID(at sender: any NSDraggingInfo) -> UUID? {
        let x = row.convert(sender.draggingLocation, from: nil).x
        return slots.first { $0.frame.minX <= x && x < $0.frame.maxX }?.id
    }

    private func track(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard UTabStripDrop.accepts(sender.draggingPasteboard, dragType) else { return [] }
        dragState.setHover(nil)
        // 别的标签条的标签拖进来不让位。
        guard let source = dragState.draggingTabID, dragState.draggingSourceGroupID == stripID else {
            dragState.setReorderPreview(nil)
            return .move
        }
        // 停在两枚之间的缝隙里：正从一枚移到下一枚，保持当前落位。
        guard let hovered = tabID(at: sender), let frame = slots.first(where: { $0.id == hovered })?.frame else { return .move }
        let x = row.convert(sender.draggingLocation, from: nil).x
        if let slot = UPaneTabReorder.slot(tabs: tabs.map(\.id), source: source, hovered: hovered, trailingHalf: x > frame.midX) {
            dragState.setReorderPreview(UPaneReorderPreview(groupID: stripID, slot: slot))
        }
        return .move
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }
    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if dragState.reorderPreview?.groupID == stripID { dragState.setReorderPreview(nil) }
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let preview = dragState.reorderPreview
        // 优先用进程内记着的拖拽源；没有时从拖拽板读。
        guard let source = dragState.draggingTabID ?? UTabStripDrop.tabID(in: sender.draggingPasteboard, dragType) else { return false }
        let hovered = tabID(at: sender)
        dragState.end()
        if let preview, preview.groupID == stripID {
            onMove(source, preview.slot)
        } else if hovered != source {
            onMove(source, hovered.map(UPaneReorderSlot.before) ?? .end)
        }
        return true
    }
}

/// 拖拽板上的标签载荷（见 `UPaneTabDragPayload`）。
enum UTabStripDrop {
    static func accepts(_ pasteboard: NSPasteboard, _ type: UTType) -> Bool {
        pasteboard.availableType(from: [NSPasteboard.PasteboardType(type.identifier)]) != nil
    }

    static func tabID(in pasteboard: NSPasteboard, _ type: UTType) -> UUID? {
        pasteboard.data(forType: NSPasteboard.PasteboardType(type.identifier)).flatMap { String(data: $0, encoding: .utf8) }.flatMap(UUID.init(uuidString:))
    }
}

private final class TabRowView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - 一枚标签

/// 自绘的一枚标签：状态点、图标、标题、脏标记、关闭钮。
final class UTabChipView: NSView, NSDraggingSource {
    var tab: UTabStripView.Tab { didSet { if tab != oldValue { reload() } } }
    var activity = UPaneTabActivity.inactive { didSet { if activity != oldValue { refresh() } } }
    /// 正被拖着：原位只留一个空槽。
    var isPlaceholder = false {
        didSet {
            guard isPlaceholder != oldValue else { return }
            // 变成空槽是瞬时的，落回标签是淡入。
            if oldValue, window != nil {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.2
                layer?.add(fade, forKey: "landing")
            }
            needsDisplay = true
        }
    }

    private weak var strip: UTabStripView?
    private var content = UPaneTabDescriptor(title: "")
    private var observation: UDObservation?
    private var accent: UDObservation?
    private var hoverArea: NSTrackingArea?
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var isHoveringClose = false { didSet { if isHoveringClose != oldValue { needsDisplay = true } } }
    /// 这次按下从哪开始（窗口坐标），拖过死区后清掉。
    private var press: NSPoint?
    private var pressedClose = false

    /// 会话进行中留一份强引用：拖到一半标签可能被关掉、被别的窗口接走，结束回调仍要送到。
    static var inFlight: Set<UTabChipView> = []
    static let deadZone: CGFloat = 5
    /// 测试替身：真的拖拽会话会卡到松开鼠标为止。
    var startSession: ((NSDraggingItem, NSEvent) -> Void)?

    init(_ tab: UTabStripView.Tab, strip: UTabStripView) {
        self.tab = tab
        self.strip = strip
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        reload()
        accent = UDObservation { [weak self] in
            _ = UD.accentInk
            self?.needsDisplay = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    /// 重新求 `descriptor`，并跟着它读到的属性走。
    func reload() {
        observation = UDObservation { [weak self] in
            guard let self, let strip else { return }
            content = strip.descriptor(tab.id)
            refresh()
        }
    }

    private func refresh() {
        setAccessibilityLabel(title)
        setAccessibilitySelected(activity != .inactive)
        // 没给说明时悬停提示就是标题，读屏不念两遍。
        setAccessibilityHelp(content.help == title ? nil : content.help)
        toolTip = content.help ?? title
        let width = measuredWidth
        if width != naturalWidth {
            naturalWidth = width
            strip?.chipSizeChanged()
        }
        needsDisplay = true
    }

    // MARK: 尺寸

    private(set) var naturalWidth: CGFloat = 0

    private var isCard: Bool { strip?.style.kind != .classic }
    private var title: String { tab.customTitle ?? content.title }
    private var isFront: Bool { activity != .inactive }
    private var iconSize: CGFloat { isCard ? 12 : 13 }
    private var closeSize: CGFloat { isCard ? 18 : 22 }
    private static let gap: CGFloat = 7
    private static let dotSize: CGFloat = 6

    private var icon: UIconRef? {
        switch content.icon {
        case .glyph(let glyph): .glyph(glyph)
        case .system(let name): .sf(name)
        case .none: nil
        }
    }

    /// 符号按字号画、宽度随符号（同 SwiftUI 版）；自绘图标是正方形。
    private func iconWidth(_ icon: UIconRef) -> CGFloat {
        if case .sf(let name) = icon { return ceil(UDNativeDrawing.symbolSize(name, size: iconSize - 0.5, weight: .regular).width) }
        return iconSize
    }

    private func titleText(_ color: NSColor) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: isCard ? UDNSFont.mono(12) : UDNSFont.font(12.5), .foregroundColor: color]
        if tab.isTransient { attributes[.obliqueness] = 0.2 }
        return NSAttributedString(string: title, attributes: attributes)
    }

    private var measuredWidth: CGFloat {
        var parts: [CGFloat] = [ceil(titleText(.labelColor).size().width), closeSize]
        if content.leadingDot != nil { parts.append(Self.dotSize) }
        if let icon { parts.append(iconWidth(icon)) }
        if content.isDirty { parts.append(Self.dotSize) }
        return parts.reduce(0, +) + Self.gap * CGFloat(parts.count - 1) + (isCard ? 14 : 19)
    }

    private var closeRect: CGRect {
        CGRect(x: bounds.maxX - (isCard ? 4 : 7) - closeSize, y: bounds.midY - closeSize / 2, width: closeSize, height: closeSize)
    }

    // MARK: 绘制

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pill = CGRect(x: 0, y: bounds.midY - UPaneGroupStyle.pillHeight / 2, width: bounds.width, height: UPaneGroupStyle.pillHeight)
        let pillPath = UDNativeDrawing.roundedPath(pill, radius: UPaneGroupStyle.pillRadius)
        guard !isPlaceholder else { return UDNativeDrawing.fill(pillPath, NSColor(UD.panelHover)) }
        let hovering = isHovering && !isFront
        if isCard {
            let inTitleBar = strip?.style.inTitleBar == true
            if isFront {
                // 标题栏里和下面内容卡同色、同样的细轮廓；卡内的标签条底色已是卡面色，活动标签亮一档。
                UDNativeDrawing.fill(pillPath, NSColor(inTitleBar ? UD.panel : UD.panelHi))
                if inTitleBar {
                    UDNativeDrawing.stroke(UDNativeDrawing.roundedPath(pill.insetBy(dx: 0.5, dy: 0.5), radius: UPaneGroupStyle.pillRadius - 0.5), NSColor(UD.border), width: 1)
                }
            } else if hovering {
                UDNativeDrawing.fill(pillPath, NSColor(UD.panelHover))
            }
        } else {
            if hovering { NSColor(UD.panelHover).setFill(); bounds.fill() }
            if activity == .active { NSColor(UD.accentInk).setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 2).fill() }
            NSColor(UD.border).setFill()
            NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        }

        var x: CGFloat = isCard ? 10 : 12
        func dot(_ color: Color) {
            UDNativeDrawing.fill(CGPath(ellipseIn: CGRect(x: x, y: bounds.midY - Self.dotSize / 2, width: Self.dotSize, height: Self.dotSize), transform: nil), NSColor(color))
            x += Self.dotSize + Self.gap
        }
        if let color = content.leadingDot { dot(color) }
        if let icon {
            let color = switch activity {
            case .active: content.accentColor ?? UD.accentInk
            case .frontUnfocused: UD.text2
            case .inactive: UD.text3
            }
            let width = iconWidth(icon), center = CGPoint(x: x + width / 2, y: bounds.midY)
            if case .sf(let name) = icon {
                UDNativeDrawing.symbol(name, size: iconSize - 0.5, weight: .regular, color: NSColor(color), center: center)
            } else {
                UDNativeDrawing.icon(icon, size: iconSize, color: NSColor(color), center: center)
            }
            x += width + Self.gap
        }
        let ink = switch activity {
        case .active: UD.text
        case .frontUnfocused: UD.text2
        case .inactive: hovering && isCard ? UD.text2 : UD.text3
        }
        let text = titleText(NSColor(ink)), size = text.size()
        text.draw(at: CGPoint(x: x, y: bounds.midY - size.height / 2))
        x += ceil(size.width) + Self.gap
        if content.isDirty { dot(content.accentColor ?? UD.accentInk) }

        let close = closeRect
        if isHoveringClose { UDNativeDrawing.fill(UDNativeDrawing.roundedPath(close, radius: 5), NSColor(UD.panelHover)) }
        // 卡片样式的后台标签平时不显示 ×，悬停才出来。
        guard !isCard || isFront || isHovering || isHoveringClose else { return }
        UDNativeDrawing.symbol("xmark", size: 9, weight: .semibold, color: NSColor(isHoveringClose ? UD.text : isCard ? UD.text3 : UD.text2),
                               center: CGPoint(x: close.midX, y: close.midY))
    }

    // MARK: 悬停

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if hoverArea == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
            addTrackingArea(area)
            hoverArea = area
        }
        // 滚动、让位把标签从指针下挪走时收不到 exited。
        if isHovering, let window, !visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { endHover() }
    }

    override func mouseEntered(with event: NSEvent) { hover(event) }
    override func mouseMoved(with event: NSEvent) { hover(event) }
    override func mouseExited(with event: NSEvent) { endHover() }

    private func hover(_ event: NSEvent) {
        isHovering = true
        isHoveringClose = closeRect.contains(convert(event.locationInWindow, from: nil))
    }

    private func endHover() {
        isHovering = false
        isHoveringClose = false
    }

    override func viewDidHide() {
        super.viewDidHide()
        endHover()
    }

    // MARK: 按下与拖动

    /// 标题栏里按在标签上不能变成拖窗口。
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        pressedClose = closeRect.contains(convert(event.locationInWindow, from: nil))
        // Control + 左键是右键菜单。
        guard !pressedClose, !event.modifierFlags.contains(.control) else { return super.mouseDown(with: event) }
        press = event.locationInWindow
        // 按下即切换，对齐浏览器标签；等抬起才切读起来像输入延迟。
        strip?.onActivate(tab.id)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = press else { return }
        let now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) >= Self.deadZone else { return }
        press = nil
        beginDrag(with: event, from: start)
    }

    override func mouseUp(with event: NSEvent) {
        press = nil
        defer { pressedClose = false }
        if pressedClose, closeRect.contains(convert(event.locationInWindow, from: nil)) { strip?.onRequestClose(tab.id) }
    }

    /// 中键关闭，同浏览器。
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, bounds.contains(convert(event.locationInWindow, from: nil)) else { return super.otherMouseUp(with: event) }
        strip?.onRequestClose(tab.id)
    }

    override func menu(for event: NSEvent) -> NSMenu? { strip?.menuProvider?(tab.id) }

    private func beginDrag(with event: NSEvent, from start: NSPoint) {
        guard let strip else { return }
        strip.dragState.beginSession(tabID: tab.id, groupID: strip.stripID)
        let image = dragImage()
        let to = convert(event.locationInWindow, from: nil), from = convert(start, from: nil)
        let item = NSDraggingItem(pasteboardWriter: UPaneTabDragPayload.pasteboardItem(tabID: tab.id, type: strip.dragType))
        // 预览以标签为中心，补上死区里已经走过的那一段，不然会一直落后光标。
        item.setDraggingFrame(CGRect(x: bounds.midX + to.x - from.x - image.size.width / 2, y: bounds.midY + to.y - from.y - image.size.height / 2,
                                     width: image.size.width, height: image.size.height), contents: image)
        Self.inFlight.insert(self)
        if let startSession { startSession(item, event) } else { beginDraggingSession(with: [item], event: event, source: self) }
    }

    /// 跟随光标的小卡片：图标 + 标题。
    private func dragImage() -> NSImage {
        let text = NSAttributedString(string: title, attributes: [.font: UDNSFont.font(12), .foregroundColor: NSColor(UD.text2)]), textSize = text.size()
        let iconWidth: CGFloat = icon == nil ? 0 : 18
        let size = NSSize(width: ceil(textSize.width) + iconWidth + 20, height: ceil(textSize.height) + 12), icon = icon
        let appearance = effectiveAppearance
        return NSImage(size: size, flipped: true) { rect in
            appearance.performAsCurrentDrawingAppearance {
                UDNativeDrawing.fill(UDNativeDrawing.roundedPath(rect, radius: 7), NSColor(UD.overlay))
                UDNativeDrawing.stroke(UDNativeDrawing.roundedPath(rect.insetBy(dx: 0.5, dy: 0.5), radius: 6.5), NSColor(UD.borderHi), width: 1)
                if let icon { UDNativeDrawing.icon(icon, size: 12, color: NSColor(UD.text3), center: CGPoint(x: 16, y: rect.midY)) }
                text.draw(at: CGPoint(x: 10 + iconWidth, y: rect.midY - textSize.height / 2))
            }
            return true
        }
    }

    // MARK: NSDraggingSource

    /// 只在本 app 内移动：载荷是进程内的 id。
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragEnded(at: screenPoint, operation: operation)
    }

    /// 落下、取消、松在窗口外都只到这里一次。先清状态再交给调用方：它可能当场拖出一个新窗口。
    func dragEnded(at screenPoint: NSPoint, operation: NSDragOperation) {
        Self.inFlight.remove(self)
        strip?.dragState.end()
        strip?.onDragEnded?(tab.id, screenPoint, !operation.isEmpty)
    }

    // MARK: 辅助功能

    override func accessibilityPerformPress() -> Bool {
        strip?.onActivate(tab.id)
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: String(localized: "关闭", bundle: ModuleBundle.bundle, comment: "关闭标签页")) { [weak self] in
            guard let self else { return false }
            strip?.onRequestClose(tab.id)
            return true
        }]
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = strip?.menuProvider?(tab.id) else { return false }
        return menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    }
}
#endif
