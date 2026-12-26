#if canImport(AppKit)
import AppKit
import SwiftUI

// 助手面板里的小卡片：工具调用、审批、排队消息、空状态、`/` 命令菜单。
// 都是纯展示：宽度由约束给，高度贴内容，变高变矮后外层的消息流会跟着重排。
// 大块区域不铺灰底，用细边框分界。

// MARK: - 共用

/// 圆角底 + 描边。颜色给闭包：每次绘制时取，跟随深浅色和强调色。
package final class UDSurfaceView: NSView {
    package var fill: () -> NSColor? { didSet { needsDisplay = true } }
    package var stroke: () -> NSColor? { didSet { needsDisplay = true } }
    private let radius: CGFloat

    package init(radius: CGFloat, fill: @escaping () -> NSColor? = { nil }, stroke: @escaping () -> NSColor? = { nil }) {
        self.radius = radius
        self.fill = fill
        self.stroke = stroke
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        UDAccentRefresh.shared.add(self)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError() }

    package override var isFlipped: Bool { true }

    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    package override func draw(_ dirtyRect: NSRect) {
        if let color = fill() { UDNativeDrawing.fill(UDNativeDrawing.roundedPath(bounds, radius: radius), color) }
        if let color = stroke() { UDNativeDrawing.stroke(UDNativeDrawing.roundedPath(bounds.insetBy(dx: 0.5, dy: 0.5), radius: max(radius - 0.5, 0)), color, width: 1) }
    }
}

extension NSView {
    /// 铺满父视图，四边各留 `insets`。
    package func udPin(_ child: NSView, insets: NSEdgeInsets = NSEdgeInsetsZero) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left), child.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            child.topAnchor.constraint(equalTo: topAnchor, constant: insets.top), child.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
        ])
    }
}

/// 竖排、每一项铺满宽度。
package final class UDColumnView: NSStackView {
    package init(_ views: [NSView] = [], spacing: CGFloat) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        self.spacing = spacing
        views.forEach(addFullWidth)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError() }

    package func addFullWidth(_ view: NSView) {
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    package func replaceAll(_ views: [NSView]) {
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        views.forEach(addFullWidth)
    }
}

/// `UDLongText` 的 AppKit 外壳：可选中的等宽长文字，高度贴内容，超过 `maxHeight` 就在里面滚。
package final class UDLongTextBox: NSView {
    private let scroll = UDLongTextScrollView()
    private let font: NSFont
    private let inset: CGFloat
    private let maxHeight: CGFloat
    private var text = ""
    private var measured: (text: String, width: CGFloat)?
    private lazy var height = heightAnchor.constraint(equalToConstant: 0)

    init(fontSize: CGFloat, inset: CGFloat = 0, maxHeight: CGFloat) {
        font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        self.inset = inset
        self.maxHeight = maxHeight
        super.init(frame: .zero)
        udPin(scroll)
        height.isActive = true
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, color: Color) {
        self.text = text
        scroll.apply(text: text, font: font, color: color, inset: inset)
        measure()
    }

    package override func layout() {
        super.layout()
        measure()
    }

    private func measure() {
        guard bounds.width > 0, measured?.width != bounds.width || measured?.text != text else { return }
        measured = (text, bounds.width)
        height.constant = UDTextMeasure.height(of: text, font: font, width: bounds.width - inset * 2, cap: maxHeight - inset * 2) + inset * 2
    }
}

/// 行尾的小图标钮：20×20，平时没有底；所在的行没被指着时压淡。
package final class UDInlineIconButton: UDNativeButton {
    package var isDimmed = false { didSet { if isDimmed != oldValue { refresh() } } }
    private let systemImage: String

    package init(_ systemImage: String, name: String, help: String? = nil, onPress: @escaping () -> Void) {
        self.systemImage = systemImage
        super.init()
        self.onPress = onPress
        setAccessibilityLabel(name)
        toolTip = help ?? name
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    override var contentSize: CGSize { CGSize(width: 20, height: 20) }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: 5) }

    override func drawContent() {
        if showsHover { UDNativeDrawing.fill(shapePath, NSColor(UD.uw06)) }
        UDNativeDrawing.symbol(systemImage, size: 10, weight: .medium, color: showsHover ? UDNSColor.text : isDimmed ? UDNSColor.text4 : UDNSColor.text3,
                               center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

// MARK: - 工具调用

/// 一条工具调用，对应 SwiftUI 的 `UDAgentToolTrace`：默认收成一行，点开看完整参数和结果；失败时自动展开。
public final class UDAgentToolTraceView: NSView {
    public typealias Status = UDAgentToolTrace.Status

    public private(set) var isExpanded = false

    private var status = Status.pending
    private var arguments = "", result: String?, resultLength: Int?
    private var hasShown = false
    private let header = Header()
    private let surface: UDSurfaceView
    private let column = UDColumnView(spacing: 6)
    private var top: NSLayoutConstraint!, bottom: NSLayoutConstraint!

    public init() {
        surface = UDSurfaceView(radius: UD.Radius.md)
        super.init(frame: .zero)
        udPin(surface)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        top = column.topAnchor.constraint(equalTo: topAnchor)
        bottom = column.bottomAnchor.constraint(equalTo: bottomAnchor)
        NSLayoutConstraint.activate([top, bottom, column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                                     column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)])
        column.addFullWidth(header)
        surface.stroke = { [weak self] in
            guard let self else { return nil }
            return status == .failed ? NSColor(UD.danger.opacity(0.4)) : isExpanded ? UDNSColor.border : nil
        }
        header.onPress = { [weak self] in
            guard let self else { return }
            setExpanded(!isExpanded)
        }
        setExpanded(false)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    /// - Parameter resultLength: 结果的字符数，手里已有就传进来，免得每次都从头数。
    public func show(name: String, arguments: String, result: String? = nil, resultLength: Int? = nil, status: Status) {
        let failed = status == .failed && (!hasShown || UDAgentToolTrace.shouldAutoExpand(from: self.status, to: status))
        let bodyChanged = arguments != self.arguments || result != self.result || (status == .failed) != (self.status == .failed)
        hasShown = true
        self.status = status
        self.arguments = arguments
        self.result = result
        self.resultLength = result.map { resultLength ?? $0.count }
        header.show(name: name, arguments: hasArguments ? arguments.udSingleLineHead : "", status: status,
                    detail: self.resultLength.map { String(localized: "\($0) 字符", bundle: ModuleBundle.bundle, comment: "工具结果的字符数") })
        surface.needsDisplay = true
        if failed { setExpanded(true) } else if bodyChanged, isExpanded { rebuildBody() }
    }

    private var hasArguments: Bool { !arguments.isEmpty && arguments != "{}" }

    public func setExpanded(_ expanded: Bool) {
        isExpanded = expanded
        header.isExpanded = expanded
        top.constant = expanded ? 10 : 4
        bottom.constant = expanded ? -10 : -4
        surface.needsDisplay = true
        rebuildBody()
    }

    private func rebuildBody() {
        column.arrangedSubviews.dropFirst().forEach { $0.removeFromSuperview() }
        guard isExpanded else { return }
        func add(_ text: String, color: Color, maxHeight: CGFloat) {
            let box = UDLongTextBox(fontSize: UDTextStyle.metric.size, maxHeight: maxHeight)
            box.show(text, color: color)
            column.addFullWidth(box)
        }
        if hasArguments { add(arguments, color: UD.text3, maxHeight: arguments.utf8.count <= UDAgentToolTrace.displayCap ? 100_000 : 240) }
        if let result { add(UDAgentToolTrace.truncated(result, length: resultLength), color: status == .failed ? UD.danger : UD.text2, maxHeight: 100_000) }
    }

    private final class Header: UDNativeButton {
        var isExpanded = false {
            didSet {
                setAccessibilityExpanded(isExpanded)
                refresh()
            }
        }
        private var arguments = "", detail: String?, status = Status.pending
        private var spinner: NSProgressIndicator?
        private static let font = UDTextStyle.metric.nsFont, detailFont = UDTextStyle.label.nsFont

        init() {
            super.init()
            setContentHuggingPriority(.init(1), for: .horizontal)
            allowTextCompression()
        }

        func show(name: String, arguments: String, status: Status, detail: String?) {
            title = name
            self.arguments = arguments
            self.detail = detail
            self.status = status
            setAccessibilityLabel(arguments.isEmpty ? name : "\(name) \(arguments)")
            setAccessibilityValue(detail)
            if status == .running, spinner == nil {
                let view = NSProgressIndicator()
                view.style = .spinning
                view.controlSize = .mini
                view.setAccessibilityElement(false)
                view.startAnimation(nil)
                addSubview(view)
                spinner = view
            } else if status != .running {
                spinner?.removeFromSuperview()
                spinner = nil
            }
            needsLayout = true
            refresh()
        }

        override var contentSize: CGSize { CGSize(width: NSView.noIntrinsicMetric, height: UDTextStyle.metric.line) }

        override func layout() {
            super.layout()
            spinner?.frame = CGRect(x: leadingX(0, width: 12), y: bounds.midY - 6, width: 12, height: 12)
        }

        override func drawContent() {
            let midY = bounds.midY
            func symbol(_ name: String, _ color: NSColor) {
                UDNativeDrawing.symbol(name, size: 10, weight: .regular, color: color, center: CGPoint(x: leadingX(0, width: 14) + 7, y: midY))
            }
            switch status {
            case .pending: symbol("circle.dashed", UDNSColor.text4)
            case .running: break
            case .done: symbol("wrench.and.screwdriver", UDNSColor.accentInk)
            case .failed: symbol("exclamationmark.triangle", UDNSColor.danger)
            }
            UDNativeDrawing.symbol(isExpanded ? "chevron.down" : "chevron.forward", size: 8, weight: .semibold,
                                   color: showsHover ? UDNSColor.text2 : UDNSColor.text4, center: CGPoint(x: leadingX(bounds.width - 10, width: 10) + 5, y: midY))
            var trailing = bounds.width - 16
            func text(_ value: String, font: NSFont, color: NSColor, x: CGFloat, width: CGFloat) {
                UDPanelNativeStyle.drawSingleLine(value, font: font, color: color, x: leadingX(x, width: width), width: width, centerY: midY)
            }
            if let detail {
                let width = UDPanelNativeStyle.textWidth(detail, font: Self.detailFont)
                trailing -= width
                text(detail, font: Self.detailFont, color: UDNSColor.text3, x: trailing, width: width)
                trailing -= 6
            }
            let nameWidth = min(UDPanelNativeStyle.textWidth(title, font: Self.font), max(trailing - 20, 0))
            text(title, font: Self.font, color: status == .failed ? UDNSColor.danger : showsHover ? UDNSColor.text : UDNSColor.text2, x: 20, width: nameWidth)
            let x = 20 + nameWidth + 6
            if !isExpanded, !arguments.isEmpty, trailing - x > 12 { text(arguments, font: Self.font, color: UDNSColor.text3, x: x, width: trailing - x) }
        }
    }
}

// MARK: - 审批

/// 需要用户点头的操作，对应 SwiftUI 的 `UDAgentApprovalCard`。内容固定，换一个请求就换一张卡。
public final class UDAgentApprovalCardView: NSView {
    let denyButton: UDButtonView, allowButton: UDButtonView
    private(set) var allowForSessionButton: UDButtonView?
    private let actions = NSStackView()
    private let actionRows = UDColumnView(spacing: 6)

    /// - Parameters:
    ///   - note: 审批策略转人工的说明；nil 不显示。
    ///   - isDestructive: 允许钮用危险色。
    ///   - onAllowForSession: 不给就没有「本会话允许」。
    public init(title: String = String(localized: "需要确认", bundle: ModuleBundle.bundle), toolName: String, reason: String? = nil, note: String? = nil, detail: String,
                isDestructive: Bool = false, onDeny: @escaping () -> Void, onAllow: @escaping () -> Void, onAllowForSession: (() -> Void)? = nil) {
        denyButton = UDButtonView(String(localized: "拒绝", bundle: ModuleBundle.bundle), style: .secondary)
        allowButton = UDButtonView(String(localized: "允许", bundle: ModuleBundle.bundle), style: isDestructive ? .danger : .primary)
        super.init(frame: .zero)
        denyButton.onPress = onDeny
        allowButton.onPress = onAllow

        let head = NSStackView(views: [UDSymbolView("exclamationmark.shield", size: 11, color: UDNSColor.warning),
                                       UDLabel(title, style: .emphasis, lines: 1), UDLabel(toolName, style: .metric, color: UDNSColor.text3, lines: 1, yieldsWidth: true)])
        head.spacing = 6
        let code = UDLongTextBox(fontSize: 11, inset: 8, maxHeight: 180)
        code.show(detail, color: UD.text)
        let codeBox = UDSurfaceView(radius: UD.Radius.sm, fill: { UDNSColor.panel }, stroke: { UDNSColor.border })
        codeBox.udPin(code)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        [spacer, denyButton, allowButton].forEach(actions.addArrangedSubview)
        actions.spacing = 8
        if let onAllowForSession {
            allowForSessionButton = UDButtonView(String(localized: "本会话允许", bundle: ModuleBundle.bundle), style: .ghost, onPress: onAllowForSession)
            allowForSessionButton.map { actions.insertArrangedSubview($0, at: 1) }
        }
        actionRows.addFullWidth(actions)

        var rows: [NSView] = [head]
        if let reason, !reason.isEmpty { rows.append(UDLabel(reason, style: .note, color: UDNSColor.text2)) }
        rows.append(codeBox)
        if let note, !note.isEmpty {
            let row = NSStackView(views: [UDSymbolView("info.circle", size: 11, color: UDNSColor.text3), UDLabel(note, style: .label, color: UDNSColor.text3, yieldsWidth: true)])
            row.alignment = .top
            row.spacing = 5
            rows.append(row)
        }
        rows.append(actionRows)
        udPin(UDSurfaceView(radius: UD.Radius.md, fill: { NSColor(UD.warning.opacity(0.05)) }, stroke: { NSColor(UD.warning.opacity(0.45)) }))
        udPin(UDColumnView(rows, spacing: 9), insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "\(title)：\(toolName)", bundle: ModuleBundle.bundle, comment: "审批卡片读屏标签：标题：工具名"))
    }

    /// 窄面板里三个按钮并排放不下时，「本会话允许」另起一行，不把字截掉。
    public override func layout() {
        super.layout()
        guard let session = allowForSessionButton, bounds.width > 0 else { return }
        let needed = [session, denyButton, allowButton].reduce(20 + 24) { $0 + $1.intrinsicContentSize.width }
        let isStacked = session.superview === actionRows
        guard (needed > bounds.width) != isStacked else { return }
        session.removeFromSuperview()
        if isStacked {
            actions.insertArrangedSubview(session, at: 1)
        } else {
            actionRows.addArrangedSubview(session)
            session.trailingAnchor.constraint(equalTo: actionRows.trailingAnchor).isActive = true
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }
}

// MARK: - 排队消息

/// 助手忙碌时排着队的消息，对应 SwiftUI 的 `UDAgentQueueStrip`。整行可点 = 载回输入框编辑；没有消息时高度为 0。
public final class UDAgentQueueStripView: NSView {
    /// 不给就没有「立即发送」。
    public var onSendNow: ((UUID) -> Void)?
    public var onEdit: (UUID) -> Void = { _ in }
    public var onRemove: (UUID) -> Void = { _ in }
    public var items: [UDAgentQueueItem] = [] { didSet { if items != oldValue { rebuild() } } }

    private let column = UDColumnView(spacing: 1)
    private let surface = UDSurfaceView(radius: UDAgentQueueLayout.trayRadius, stroke: { UDNSColor.border })
    private lazy var empty = heightAnchor.constraint(equalToConstant: 0)

    public init() {
        super.init(frame: .zero)
        clipsToBounds = true
        udPin(surface)
        let inset = UDAgentQueueLayout.trayInset
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        let bottom = column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset)
        bottom.priority = .init(999)
        NSLayoutConstraint.activate([column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset), column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
                                     column.topAnchor.constraint(equalTo: topAnchor, constant: inset), bottom])
        rebuild()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private func rebuild() {
        empty.isActive = items.isEmpty
        surface.isHidden = items.isEmpty
        column.replaceAll(items.map { item in
            Row(item, onSendNow: item.sendsAtNextStep || onSendNow == nil ? nil : { [weak self] in self?.onSendNow?(item.id) },
                onEdit: { [weak self] in self?.onEdit(item.id) }, onRemove: { [weak self] in self?.onRemove(item.id) })
        })
    }

    private final class Row: UDNativeButton {
        private let buttons: [UDInlineIconButton]
        private let item: UDAgentQueueItem
        private static let nextStep = String(localized: "下一步送达", bundle: ModuleBundle.bundle)

        init(_ item: UDAgentQueueItem, onSendNow: (() -> Void)?, onEdit: @escaping () -> Void, onRemove: @escaping () -> Void) {
            self.item = item
            var buttons: [UDInlineIconButton] = []
            if let onSendNow {
                buttons.append(UDInlineIconButton("arrow.up", name: String(localized: "立即发送", bundle: ModuleBundle.bundle),
                                                  help: String(localized: "立即发送：不打断当前回复，这一步跑完就送达", bundle: ModuleBundle.bundle), onPress: onSendNow))
            }
            buttons.append(UDInlineIconButton("pencil", name: String(localized: "编辑", bundle: ModuleBundle.bundle), onPress: onEdit))
            buttons.append(UDInlineIconButton("xmark", name: String(localized: "移除", bundle: ModuleBundle.bundle), onPress: onRemove))
            self.buttons = buttons
            super.init()
            onPress = onEdit
            buttons.forEach(addSubview)
            setContentHuggingPriority(.init(1), for: .horizontal)
            allowTextCompression()
            // 行尾的按钮并进这一行，作为命名动作：读屏一条消息只停一次。
            setAccessibilityLabel(String(localized: "排队消息：\(item.text)", bundle: ModuleBundle.bundle))
            setAccessibilityValue(item.sendsAtNextStep ? Self.nextStep : nil)
            setAccessibilityHelp(String(localized: "点按载入到输入框编辑", bundle: ModuleBundle.bundle))
            setAccessibilityCustomActions(buttons.map { button in
                NSAccessibilityCustomAction(name: button.accessibilityLabel() ?? "") { [weak button] in
                    button?.onPress?()
                    return button != nil
                }
            })
        }

        override var contentSize: CGSize { CGSize(width: NSView.noIntrinsicMetric, height: UDAgentQueueLayout.rowHeight) }
        override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: UDAgentQueueLayout.rowRadius) }

        override func refresh() {
            super.refresh()
            buttons.forEach { $0.isDimmed = !isHovering }
        }

        override func layout() {
            super.layout()
            for (index, button) in buttons.reversed().enumerated() {
                button.frame = CGRect(x: leadingX(bounds.width - 4 - CGFloat(index + 1) * 20, width: 20), y: bounds.midY - 10, width: 20, height: 20)
            }
        }

        override func drawContent() {
            if showsHover { UDNativeDrawing.fill(shapePath, UDNSColor.uw04) }
            let midY = bounds.midY
            UDNativeDrawing.symbol(item.sendsAtNextStep ? "arrow.turn.down.right" : "clock", size: 10, weight: .medium,
                                   color: item.sendsAtNextStep ? UDNSColor.accentInk : UDNSColor.text4, center: CGPoint(x: leadingX(8, width: 14) + 7, y: midY))
            var end = bounds.width - 4 - CGFloat(buttons.count) * 20 - 7
            func text(_ value: String, style: UDTextStyle, color: NSColor, x: CGFloat, width: CGFloat) {
                UDPanelNativeStyle.drawSingleLine(value, font: style.nsFont, color: color, x: leadingX(x, width: width), width: width, centerY: midY, alignment: isRTL ? .right : .left)
            }
            if item.sendsAtNextStep {
                let width = UDPanelNativeStyle.textWidth(Self.nextStep, font: UDTextStyle.label.nsFont)
                end -= width
                text(Self.nextStep, style: .label, color: UDNSColor.text4, x: end, width: width)
                end -= 7
            }
            text(item.text.udSingleLineHead, style: .note, color: UDNSColor.text2, x: 29, width: max(end - 29, 0))
        }
    }
}

// MARK: - 空状态

/// 还没有对话时的说明和起手提示，对应 SwiftUI 的 `UDAgentEmptyState`。
public final class UDAgentEmptyStateView: NSView {
    public typealias Capability = UDAgentEmptyState.Capability

    public init(systemImage: String = "sparkles", title: String, message: String, capabilities: [Capability] = [],
                suggestionsTitle: String = String(localized: "可以从这里开始", bundle: ModuleBundle.bundle), suggestions: [String] = [], actionTitle: String? = nil,
                onSuggestion: @escaping (String) -> Void = { _ in }, onAction: @escaping () -> Void = {}) {
        super.init(frame: .zero)
        let badge = UDSurfaceView(radius: 12, fill: { UDNSColor.accentTint })
        let symbol = UDSymbolView(systemImage, size: 19, weight: .medium)
        symbol.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(symbol)
        NSLayoutConstraint.activate([badge.widthAnchor.constraint(equalToConstant: 42), badge.heightAnchor.constraint(equalToConstant: 42),
                                     symbol.centerXAnchor.constraint(equalTo: badge.centerXAnchor), symbol.centerYAnchor.constraint(equalTo: badge.centerYAnchor)])
        let column = UDColumnView(spacing: 18)
        let intro = UDColumnView(spacing: 10)
        intro.addArrangedSubview(badge)
        intro.addFullWidth(UDLabel(title, style: .section))
        intro.addFullWidth(UDLabel(message, style: .body, color: UDNSColor.text3))
        column.addFullWidth(intro)

        if !capabilities.isEmpty {
            let row = NSStackView(views: capabilities.map { item in
                let label = UDLabel(item.title, style: .label, color: UDNSColor.text3, lines: 1)
                let cell = NSStackView(views: [UDSymbolView(item.systemImage, size: 11, color: UDNSColor.text3), label])
                cell.orientation = .vertical
                cell.spacing = 5
                return cell
            })
            row.distribution = .fillEqually
            row.spacing = 10
            column.addFullWidth(row)
        }
        if !suggestions.isEmpty {
            let list = UDColumnView([UDLabel(suggestionsTitle, style: .label, color: UDNSColor.text4)], spacing: 7)
            for text in suggestions { list.addFullWidth(Suggestion(text) { onSuggestion(text) }) }
            column.addFullWidth(list)
        }
        if let actionTitle { column.addArrangedSubview(UDButtonView(actionTitle, style: .secondary, onPress: onAction)) }
        udPin(column, insets: NSEdgeInsets(top: 12, left: 0, bottom: 12, right: 0))
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    final class Suggestion: UDNativeButton {
        init(_ title: String, onPress: @escaping () -> Void) {
            super.init()
            self.title = title
            self.onPress = onPress
            toolTip = title
            setContentHuggingPriority(.init(1), for: .horizontal)
            allowTextCompression()
        }

        override var contentSize: CGSize { CGSize(width: NSView.noIntrinsicMetric, height: 32) }
        override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: UD.Radius.md) }

        override func drawContent() {
            if showsHover { UDNativeDrawing.fill(shapePath, UDNSColor.panelHover) }
            UDNativeDrawing.stroke(UDNativeDrawing.roundedPath(bounds.insetBy(dx: 0.5, dy: 0.5), radius: UD.Radius.md - 0.5), UDNSColor.border, width: 1)
            UDNativeDrawing.symbol("arrow.up.right", size: 9, weight: .semibold, color: UDNSColor.accentInk, center: CGPoint(x: leadingX(10, width: 10) + 5, y: bounds.midY))
            let width = max(bounds.width - 38, 0)
            UDPanelNativeStyle.drawSingleLine(title, font: UDTextStyle.note.nsFont, color: showsHover ? UDNSColor.text : UDNSColor.text2, x: leadingX(28, width: width), width: width,
                                              centerY: bounds.midY, alignment: isRTL ? .right : .left)
        }
    }
}

// MARK: - `/` 命令菜单

/// 输入框上方的命令菜单，对应 SwiftUI 的 `UDSlashMenu`。键盘由输入框那边处理，这里只画高亮、接点击。
public final class UDSlashMenuView: NSView {
    public var onSelect: (UDSlashMenuItem) -> Void = { _ in }

    private var items: [UDSlashMenuItem] = []
    private(set) var rows: [Row] = []
    private let scroll = NSScrollView()
    private let list = FlippedStack()
    private lazy var height = heightAnchor.constraint(equalToConstant: 0)
    private let maxHeight: CGFloat

    public init(maxHeight: CGFloat = 260) {
        self.maxHeight = maxHeight
        super.init(frame: .zero)
        udPin(UDSurfaceView(radius: UD.Radius.lg, fill: { UDNSColor.overlay }, stroke: { UDNSColor.border }))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        udPin(scroll, insets: NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 1))
        height.priority = .init(480)
        height.isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "命令", bundle: ModuleBundle.bundle, comment: "斜杠命令菜单的读屏标签"))
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public func show(_ items: [UDSlashMenuItem], selectedID: String?) {
        if items != self.items {
            self.items = items
            rows.forEach { $0.removeFromSuperview() }
            rows = items.map { item in Row(item) { [weak self] in self?.onSelect(item) } }
            rows.forEach(list.addSubview)
            height.constant = min(Row.height * CGFloat(items.count) + CGFloat(max(items.count - 1, 0)) + 10, maxHeight)
            needsLayout = true
        }
        for row in rows { row.isSelected = row.item.id == selectedID }
        layoutSubtreeIfNeeded()
        if let row = rows.first(where: \.isSelected) { row.scrollToVisible(row.bounds.insetBy(dx: 0, dy: -4)) }
    }

    public override func layout() {
        super.layout()
        let width = scroll.contentSize.width
        var y: CGFloat = 4
        for row in rows {
            row.frame = CGRect(x: 4, y: y, width: max(width - 8, 0), height: Row.height)
            y += Row.height + 1
        }
        list.frame = CGRect(x: 0, y: 0, width: width, height: y + 3)
    }

    private final class FlippedStack: NSView { override var isFlipped: Bool { true } }

    final class Row: UDNativeButton {
        static let height: CGFloat = 30
        let item: UDSlashMenuItem
        var isSelected = false {
            didSet {
                guard isSelected != oldValue else { return }
                setAccessibilitySelected(isSelected)
                refresh()
            }
        }

        init(_ item: UDSlashMenuItem, onPress: @escaping () -> Void) {
            self.item = item
            super.init()
            self.onPress = onPress
            setAccessibilityLabel(["/" + item.trigger, item.title, item.subtitle].filter { !$0.isEmpty }.joined(separator: " "))
        }

        override func drawContent() {
            if isSelected { UDNativeDrawing.fill(shapePath, NSColor(UD.accentSoft)) } else if showsHover { UDNativeDrawing.fill(shapePath, UDNSColor.rowHover) }
            UDNativeDrawing.symbol(item.systemImage, size: 11, weight: .regular, color: isSelected ? UDNSColor.accentInk : UDNSColor.text3,
                                   center: CGPoint(x: leadingX(8, width: 16) + 8, y: bounds.midY))
            var x: CGFloat = 33
            let end = bounds.width - 8
            func text(_ value: String, font: NSFont, color: NSColor, alignment: NSTextAlignment = .left, width limit: CGFloat? = nil) {
                let width = min(UDPanelNativeStyle.textWidth(value, font: font), max(limit ?? end - x, 0))
                guard width > 8 else { return }
                UDPanelNativeStyle.drawSingleLine(value, font: font, color: color, x: leadingX(x, width: width), width: width, centerY: bounds.midY)
                x += width + 9
            }
            text("/" + item.trigger, font: UDNSFont.mono(11.5, weight: .medium), color: UDNSColor.text)
            text(item.title, font: UDNSFont.font(12), color: UDNSColor.text2)
            guard !item.subtitle.isEmpty else { return }
            // 说明靠右；放不下时从右边截。
            let natural = UDPanelNativeStyle.textWidth(item.subtitle, font: UDNSFont.font(11))
            x = max(x, end - natural)
            text(item.subtitle, font: UDNSFont.font(11), color: UDNSColor.text4)
        }
    }
}
#endif
