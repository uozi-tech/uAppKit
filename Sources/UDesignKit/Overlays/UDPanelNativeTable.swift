// AppKit 专属组件：iOS 目标（uTermMobile 只消费 Tokens 层）整文件跳过。
#if os(macOS)
import AppKit
import SwiftUI

// MARK: - 共享样式与绘制原语

/// 浮层原生列表（`UDMenu` / `UDModelPicker`）共享的字体、颜色与绘制辅助。
/// 字体与动态色一次建好（`static let`），不在 `draw` 里反复构造。
@MainActor
enum UDPanelNativeStyle {
    static let labelFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    static let detailFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
    static let groupTitleFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    static let loadingFont = NSFont.systemFont(ofSize: 10, weight: .regular)
    static let emptyFont = NSFont.systemFont(ofSize: 12, weight: .regular)
    static let shortcutFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)

    /// 悬停行底：白 5% / 黑 5%（与原 SwiftUI `UD.dyn(.white(0.05), .black(0.05))` 一致）。
    static let hoverBackground = UD.dynNS(.white(0.05), .black(0.05))

    static let labelLineHeight: CGFloat = singleLineHeight(labelFont)
    static let detailLineHeight: CGFloat = singleLineHeight(detailFont)
    static let groupTitleLineHeight: CGFloat = singleLineHeight(groupTitleFont)
    static let emptyLineHeight: CGFloat = singleLineHeight(emptyFont)

    static func singleLineHeight(_ font: NSFont) -> CGFloat {
        // 对齐 SwiftUI 单行 Text 高度：ceil(ascender - descender + leading)。
        ceil(font.ascender - font.descender + font.leading)
    }

    static func textWidth(_ value: String, font: NSFont) -> CGFloat {
        guard !value.isEmpty else { return 0 }
        return ceil((value as NSString).size(withAttributes: [.font: font]).width)
    }

    /// 测量多行折行文本高度；`maxLines > 0` 时按行数封顶。
    static func wrappedTextHeight(_ value: String, font: NSFont, width: CGFloat, maxLines: Int = 0) -> CGFloat {
        let oneLine = singleLineHeight(font)
        guard !value.isEmpty, width > 0 else { return oneLine }
        // 快速路径：无显式换行/制表符且按最宽 CJK 字符估算也不超过一行，跳过 CoreText 排版。
        let hasLineBreakOrTab = value.unicodeScalars.contains {
            $0 == "\n" || $0 == "\r" || $0 == "\t" || $0 == "\u{2028}" || $0 == "\u{2029}"
        }
        if !hasLineBreakOrTab, CGFloat(value.utf16.count) * (font.pointSize + 1) <= width {
            return oneLine
        }
        let rect = (value as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let measured = max(oneLine, ceil(rect.height))
        if maxLines > 0 {
            return min(measured, oneLine * CGFloat(maxLines))
        }
        return measured
    }

    static func drawSingleLine(
        _ value: String,
        font: NSFont,
        color: NSColor,
        x: CGFloat,
        width: CGFloat,
        centerY: CGFloat,
        alignment: NSTextAlignment = .left,
        lineBreakMode: NSLineBreakMode = .byTruncatingTail
    ) {
        guard width > 0, !value.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = lineBreakMode
        let h = singleLineHeight(font)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        (value as NSString).draw(
            with: NSRect(x: x, y: centerY - h / 2, width: width, height: h + 1),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attrs
        )
    }

    static func drawWrapped(
        _ value: String,
        font: NSFont,
        color: NSColor,
        rect: NSRect,
        alignment: NSTextAlignment = .left,
        lineBreakMode: NSLineBreakMode = .byWordWrapping
    ) {
        guard rect.width > 0, rect.height > 0, !value.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = lineBreakMode
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        (value as NSString).draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine],
            attributes: attrs
        )
    }

    /// 按符号配置画 SF Symbol，返回实际绘制宽度（未找到返回 0）。
    @discardableResult
    static func drawSymbol(
        _ name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        center: NSPoint
    ) -> CGFloat {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return 0 }
        let size = image.size
        image.draw(
            in: NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                       width: size.width, height: size.height),
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
        return size.width
    }

    static func symbolSize(_ name: String, pointSize: CGFloat, weight: NSFont.Weight) -> NSSize {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)?.size ?? NSSize(width: pointSize, height: pointSize)
    }
}

// MARK: - 无默认选区绘制的行视图

final class UDPanelNativeRowView: NSTableRowView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("UDPanelNativeRowView")

    static func dequeue(in tableView: NSTableView, owner: Any?) -> UDPanelNativeRowView {
        if let reused = tableView.makeView(withIdentifier: reuseIdentifier, owner: owner) as? UDPanelNativeRowView {
            return reused
        }
        let view = UDPanelNativeRowView()
        view.identifier = reuseIdentifier
        return view
    }

    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

// MARK: - 整表一个追踪区的原生列表

/// 浮层列表专用 `NSTableView`：
/// - 整表仅挂**一个** `NSTrackingArea`（`.inVisibleRect`），悬停命中为 O(1) 的 `row(at:)`；
/// - 滚动期间暂停鼠标悬停派发，停下后按当前光标补算一次（避免 120Hz 滚动逐帧重绘）；
/// - `acceptsFirstMouse = true`（非 key 面板首击即生效）、`acceptsFirstResponder = false`
///   （不从搜索框夺焦）、不走 `super.mouseDown` 模态循环。
final class UDPanelNativeTableView: NSTableView {
    /// 鼠标悬停行变化：`-1` 表示离开表区或无命中行。
    var onHoverRow: ((Int) -> Void)?
    /// 点击命中行。
    var onClickRow: ((Int) -> Void)?

    private var hoverArea: NSTrackingArea?
    private var pressedRow: Int?
    private var isLiveScrolling = false

    #if DEBUG
    private(set) var reloadCountForTesting = 0
    #endif

    override func reloadData() {
        pressedRow = nil
        #if DEBUG
        reloadCountForTesting += 1
        #endif
        super.reloadData()
    }

    /// 视口尺寸变化时按行高重新定表格的高，不跟着视口等量加高。`NSScrollView` 会把文档视图的
    /// `autoresizingMask` 设成宽高都跟随（自己设了也会被改回去）：视口从 0 长到最终高时，表格在行高
    /// 总和之外又多出一个视口高，滚到底就露出一整屏空白。
    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        tile()
    }

    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        // `.activeInActiveApp`：对非 key 的浮层面板（UDMenu）同样生效，且切走 app 时不误触发。
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.acceptsMouseMovedEvents = true
        updateTrackingAreas()
    }

    func setLiveScrolling(_ scrolling: Bool) {
        isLiveScrolling = scrolling
        if scrolling {
            pressedRow = nil
        } else {
            refreshHoverFromCurrentCursor()
        }
    }

    func refreshHoverFromCurrentCursor() {
        guard let window, !isLiveScrolling else { return }
        let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.intersection(visibleRect).contains(local) else {
            onHoverRow?(-1)
            return
        }
        onHoverRow?(row(at: local))
    }

    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !isLiveScrolling else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.intersection(visibleRect).contains(point) else {
            onHoverRow?(-1)
            return
        }
        onHoverRow?(row(at: point))
    }

    override func mouseExited(with event: NSEvent) {
        guard !isLiveScrolling else { return }
        onHoverRow?(-1)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.intersection(visibleRect).contains(point) else {
            pressedRow = nil
            return
        }
        let index = row(at: point)
        pressedRow = index >= 0 ? index : nil
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedRow = nil }
        guard let pressedRow else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.intersection(visibleRect).contains(point),
              row(at: point) == pressedRow else { return }
        onClickRow?(pressedRow)
    }

    /// 测试或外部模拟悬停入口。
    func dispatchHoverRow(_ row: Int) {
        onHoverRow?(row)
    }
}

// MARK: - 承载表格的透明滚动容器

/// 浮层列表专用 `NSScrollView`：
/// - 透明底、无边框、overlay 滚动条，按内容是否溢出动态显隐纵向滚动条；
/// - 未溢出时将滚轮事件透传给上层（等价 `scrollBounceBehavior(.basedOnSize)`）；
/// - 同步表列宽与容器宽度，并在首次拿到非零视口高度时触发「滚到选中项」回调；
/// - 可选托管 `UDPanelKeyRouter` 注册（随进出窗口自动挂载 / 撤销）。
final class UDPanelNativeScrollView: NSScrollView {
    let tableView: UDPanelNativeTableView
    let tableColumn: NSTableColumn

    var onLayoutReady: (() -> Void)?

    private weak var keyRouter: UDPanelKeyRouter?
    private var keyHandler: ((UDPanelNavigationKey) -> Bool)?
    private nonisolated(unsafe) var liveScrollStartObserver: NSObjectProtocol?
    private nonisolated(unsafe) var liveScrollEndObserver: NSObjectProtocol?
    private var isOverflowing = false

    init(columnIdentifier: String) {
        let table = UDPanelNativeTableView()
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.usesAlternatingRowBackgroundColors = false
        table.usesAutomaticRowHeights = false
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .noColumnAutoresizing

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(columnIdentifier))
        column.minWidth = 0
        column.maxWidth = 100_000
        table.addTableColumn(column)

        self.tableView = table
        self.tableColumn = column
        super.init(frame: .zero)

        drawsBackground = false
        borderType = .noBorder
        hasHorizontalScroller = false
        hasVerticalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsetsZero
        contentView.drawsBackground = false
        documentView = table

        liveScrollStartObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification,
            object: self,
            queue: .main
        ) { [weak table] _ in
            MainActor.assumeIsolated { table?.setLiveScrolling(true) }
        }
        liveScrollEndObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.didEndLiveScrollNotification,
            object: self,
            queue: .main
        ) { [weak table] _ in
            MainActor.assumeIsolated { table?.setLiveScrolling(false) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let obs = liveScrollStartObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = liveScrollEndObserver { NotificationCenter.default.removeObserver(obs) }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func syncKeyRouter(_ router: UDPanelKeyRouter?, handler: @escaping (UDPanelNavigationKey) -> Bool) {
        if let old = keyRouter, old !== router {
            old.unregister(self)
        }
        keyRouter = router
        keyHandler = handler
        updateKeyRouterRegistration()
    }

    func unregisterKeyRouter() {
        keyRouter?.unregister(self)
        keyRouter = nil
        keyHandler = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateKeyRouterRegistration()
    }

    private func updateKeyRouterRegistration() {
        guard let keyRouter else { return }
        if window != nil, let keyHandler {
            keyRouter.register(self, handler: keyHandler)
        } else {
            keyRouter.unregister(self)
        }
    }

    func updateColumnWidth(_ width: CGFloat) {
        let clamped = max(0, width)
        if abs(tableColumn.width - clamped) > 0.5 {
            tableColumn.width = clamped
        }
    }

    func updateOverflowState(totalContentHeight: CGFloat) {
        let viewportHeight = bounds.height
        let overflows = viewportHeight > 0.5 && totalContentHeight > viewportHeight + 0.5
        isOverflowing = overflows
        if hasVerticalScroller != overflows {
            hasVerticalScroller = overflows
        }
        if !overflows, contentView.bounds.origin.y != 0 {
            contentView.scroll(to: .zero)
            reflectScrolledClipView(contentView)
        } else if overflows {
            let maxY = max(0, totalContentHeight - viewportHeight)
            if contentView.bounds.origin.y > maxY + 0.5 {
                contentView.scroll(to: NSPoint(x: 0, y: maxY))
                reflectScrolledClipView(contentView)
            }
        }
    }

    override func layout() {
        super.layout()
        updateColumnWidth(bounds.width)
        onLayoutReady?()
    }

    override func scrollWheel(with event: NSEvent) {
        guard isOverflowing else {
            nextResponder?.scrollWheel(with: event)
            return
        }
        super.scrollWheel(with: event)
    }

    /// 将指定行滚到视口中央（用于首次打开长列表时居中显示当前选中项）。
    func scrollRowToCenter(_ row: Int) {
        guard row >= 0, row < tableView.numberOfRows else { return }
        tableView.layoutSubtreeIfNeeded()
        let rowRect = tableView.rect(ofRow: row)
        let viewportHeight = contentView.bounds.height
        let docHeight = tableView.bounds.height
        guard viewportHeight > 0.5, docHeight > viewportHeight + 0.5 else { return }
        let targetY = min(max(0, rowRect.midY - viewportHeight / 2), max(0, docHeight - viewportHeight))
        contentView.scroll(to: NSPoint(x: 0, y: targetY))
        reflectScrolledClipView(contentView)
    }
}

/// 浮层列表自绘单元格基类：统一处理鼠标透传给表格、外观变更重绘与透明图层配置。
class UDPanelNativeCellView: NSView {
    private var initialized = false

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        initialized = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var enclosingTable: UDPanelNativeTableView? {
        enclosingScrollView?.documentView as? UDPanelNativeTableView
    }

    override func mouseDown(with event: NSEvent) { enclosingTable?.mouseDown(with: event) }
    override func mouseUp(with event: NSEvent) { enclosingTable?.mouseUp(with: event) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if initialized { needsDisplay = true }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }
}
#endif
