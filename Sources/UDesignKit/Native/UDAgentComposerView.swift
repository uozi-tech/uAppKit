#if canImport(AppKit)
import AppKit
import SwiftUI

/// 助手的输入区，对应 SwiftUI 的 `UDAgentComposer`：上面是随内容长高的输入框，下面一行是工具栏和发送 / 停止。
///
/// 键盘：↩ 发送，⌥↩ 或 ⇧↩ 换行，⌘↩ 走 `onSendNow`，esc 停止。输入法组字时这些键都归输入法。
public final class UDAgentComposerView: NSView, NSTextViewDelegate {
    /// `onKey` 能截走的键：开着 `/` 菜单时上下移动、选中、收起。
    public enum Key: Sendable { case up, down, tab, enter, escape }

    public var text: String {
        get { synced }
        set {
            guard newValue != synced else { return }
            synced = newValue
            editor.replaceText(newValue)
            contentChanged()
        }
    }
    public var placeholder: String { didSet { applyPlaceholder() } }
    /// 卡片上方的一行小字；nil 不占位。
    public var status: String? {
        didSet {
            statusLabel.text = status ?? ""
            statusLabel.isHidden = status == nil
        }
    }
    public var canSend = false { didSet { updateActions() } }
    /// 正在跑：出现停止钮，esc 能停。
    public var canStop = false { didSet { updateActions() } }
    /// 工具栏左侧的控件（模型、思考深度）。
    public var toolbarItems: [NSView] = [] {
        didSet {
            toolbar.arrangedSubviews.forEach { $0.removeFromSuperview() }
            toolbarItems.forEach(toolbar.addArrangedSubview)
        }
    }
    /// 输入框上面的一排待发附件；nil 不占位。
    public var attachmentView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let attachmentView { rows.insertArrangedSubview(attachmentView, at: 0) }
        }
    }

    public var onChange: ((String) -> Void)?
    public var onSend: () -> Void = {}
    public var onSendNow: (() -> Void)?
    public var onStop: () -> Void = {}
    /// 返回 true 表示这个键已经处理了。
    public var onKey: ((Key) -> Bool)?

    let sendButton: UDComposerPrimaryButton, stopButton: UDComposerPrimaryButton
    let editor: UDEditorTextView
    private let scroll: NSScrollView
    private let placeholderLabel = NSTextField(labelWithString: "")
    private let statusLabel = UDLabel(style: .label, color: UDNSColor.text3)
    private let toolbar = NSStackView()
    private let rows = NSStackView()
    private let input = NSView()
    private let card = Card()
    private let font = UDNSFont.body
    private let minHeight: CGFloat, maxHeight: CGFloat
    private var synced = ""
    private lazy var inputHeight = input.heightAnchor.constraint(equalToConstant: minHeight)

    /// - Parameters:
    ///   - minLines: 空着时的行数。
    ///   - maxLines: 最多长到几行，再多就在里面滚。
    public init(placeholder: String, minLines: Int = 2, maxLines: Int = 8) {
        self.placeholder = placeholder
        let line = UDTextMeasure.lineHeight(font)
        minHeight = line * CGFloat(max(minLines, 1))
        maxHeight = line * CGFloat(max(maxLines, minLines, 1))
        (scroll, editor) = UDEditorTextView.makeScrollable()
        sendButton = UDComposerPrimaryButton(.send, name: String(localized: "发送", bundle: ModuleBundle.bundle), help: String(localized: "发送（↩）", bundle: ModuleBundle.bundle))
        stopButton = UDComposerPrimaryButton(.stop, name: String(localized: "停止", bundle: ModuleBundle.bundle), help: String(localized: "停止（esc）", bundle: ModuleBundle.bundle))
        super.init(frame: .zero)
        editor.font = font
        editor.textContainer?.lineFragmentPadding = 0
        editor.delegate = self
        editor.onCompositionChange = { [weak self] in self?.contentChanged() }
        scroll.scrollerStyle = .overlay
        placeholderLabel.font = font
        placeholderLabel.textColor = UDNSColor.text4
        placeholderLabel.lineBreakMode = .byTruncatingTail
        placeholderLabel.setAccessibilityElement(false)
        placeholderLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        input.udPin(scroll)
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        input.addSubview(placeholderLabel)
        sendButton.onPress = { [weak self] in self?.send() }
        stopButton.onPress = { [weak self] in self?.onStop() }

        toolbar.spacing = 2
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [toolbar, spacer, stopButton, sendButton])
        bar.spacing = 4
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 8
        rows.edgeInsets = NSEdgeInsets(top: 12, left: 8, bottom: 8, right: 8)
        for view in [input, bar] {
            rows.addArrangedSubview(view)
        }
        card.udPin(rows)
        card.onClick = { [weak self] in self?.focus() }
        statusLabel.isHidden = true
        let outer = NSStackView(views: [statusLabel, card])
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 6
        udPin(outer)
        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(equalTo: outer.widthAnchor), statusLabel.leadingAnchor.constraint(equalTo: outer.leadingAnchor, constant: 4),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: outer.trailingAnchor),
            input.leadingAnchor.constraint(equalTo: rows.leadingAnchor, constant: 14), input.trailingAnchor.constraint(equalTo: rows.trailingAnchor, constant: -14),
            bar.leadingAnchor.constraint(equalTo: rows.leadingAnchor, constant: 8), bar.trailingAnchor.constraint(equalTo: rows.trailingAnchor, constant: -8),
            inputHeight, placeholderLabel.leadingAnchor.constraint(equalTo: input.leadingAnchor), placeholderLabel.topAnchor.constraint(equalTo: input.topAnchor),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: input.trailingAnchor),
        ])
        setContentHuggingPriority(.required, for: .vertical)
        applyPlaceholder()
        updateActions()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override var isFlipped: Bool { true }

    public func focus() { window?.makeFirstResponder(editor) }
    public var isFocused: Bool { window?.firstResponder === editor }

    private func applyPlaceholder() {
        placeholderLabel.stringValue = placeholder
        editor.setAccessibilityLabel(placeholder)
    }

    private func updateActions() {
        stopButton.isHidden = !canStop
        // 忙着又不能发时只留停止。
        sendButton.isHidden = canStop && !canSend
        sendButton.isEnabled = canSend
    }

    public override func layout() {
        super.layout()
        updateHeight()
    }

    private func contentChanged() {
        placeholderLabel.isHidden = !editor.string.isEmpty
        updateHeight()
    }

    private func updateHeight() {
        guard input.bounds.width > 0 else { return }
        let height = max(UDTextMeasure.height(of: editor.string, font: font, width: input.bounds.width, cap: maxHeight), minHeight)
        if inputHeight.constant != height { inputHeight.constant = height }
    }

    /// 回车和发送钮同一个门。
    private func send() {
        if canSend { onSend() }
    }

    // MARK: 输入

    public func textDidChange(_ notification: Notification) {
        contentChanged()
        guard !editor.hasMarkedText(), editor.string != synced else { return }
        synced = editor.string
        onChange?(synced)
    }

    public func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): return onKey?(.up) ?? false
        case #selector(NSResponder.moveDown(_:)): return onKey?(.down) ?? false
        case #selector(NSResponder.insertTab(_:)):
            // 输入框里的 Tab 换到下一个控件，不往对话里塞制表符。
            if onKey?(.tab) != true { window?.selectNextKeyView(nil) }
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            window?.selectPreviousKeyView(nil)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return false }
            if onKey?(.enter) != true { send() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if onKey?(.escape) == true { return true }
            guard canStop else { return false }
            onStop()
            return true
        default: return false
        }
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isFocused, !editor.hasMarkedText(), let onSendNow, event.keyCode == 36 || event.keyCode == 76,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return super.performKeyEquivalent(with: event) }
        onSendNow()
        return true
    }

    // MARK: 卡片

    /// 浮层底、细描边、两层很淡的影子；点留白处聚焦输入框。
    private final class Card: NSView {
        var onClick: (() -> Void)?
        private let shadows = [CALayer(), CALayer()]
        private let surface = UDSurfaceView(radius: UDAgentComposerLayout.cornerRadius, fill: { UDNSColor.overlay }, stroke: { UDNSColor.border })

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            udPin(surface)
            for (layer, (radius, y)) in zip(shadows, [(CGFloat(1), CGFloat(1)), (14, 6)]) {
                layer.shadowColor = .black
                layer.shadowRadius = radius
                layer.shadowOffset = CGSize(width: 0, height: y)
                self.layer?.insertSublayer(layer, at: 0)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override func mouseDown(with event: NSEvent) { onClick?() }

        override func layout() {
            super.layout()
            applyShadows()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyShadows()
        }

        private func applyShadows() {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (layer, opacity) in zip(shadows, dark ? [Float(0.30), 0.38] : [0.035, 0.07]) {
                layer.frame = bounds
                layer.shadowPath = UDNativeDrawing.roundedPath(bounds, radius: UDAgentComposerLayout.cornerRadius)
                layer.shadowOpacity = opacity
            }
            CATransaction.commit()
        }
    }
}

/// 发送 / 停止的圆钮。
final class UDComposerPrimaryButton: UDNativeButton {
    enum Role { case send, stop }
    private let role: Role

    init(_ role: Role, name: String, help: String) {
        self.role = role
        super.init()
        setAccessibilityLabel(name)
        toolTip = help
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    override var contentSize: CGSize { CGSize(width: UDAgentComposerLayout.primarySize, height: UDAgentComposerLayout.primarySize) }
    override var shapePath: CGPath { CGPath(ellipseIn: bounds, transform: nil) }

    override func drawContent() {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        switch role {
        case .send:
            UDNativeDrawing.fill(shapePath, NSColor(!isEnabled ? UD.uw04 : showsPressed ? UD.accentPressed : showsHover ? UD.accentHover : UD.accent))
            UDNativeDrawing.symbol("arrow.up", size: 12, weight: .bold, color: isEnabled ? .white : UDNSColor.text4, center: center)
        case .stop:
            UDNativeDrawing.fill(shapePath, NSColor(showsPressed || showsHover ? UD.uw08 : UD.uw06))
            UDNativeDrawing.symbol("stop.fill", size: 9.5, weight: .bold, color: UDNSColor.text, center: center)
        }
    }
}

// MARK: - 工具栏上的下拉

/// 输入区工具栏里展开浮层的按钮，对应 `UDComposerGhostLabel`：平时没有底，悬停或展开时才有。
/// 放不下时先把文字从中间截短，再窄就只剩图标。
public final class UDComposerGhostButton: UDNativeButton {
    public var systemImage: String? { didSet { if systemImage != oldValue { contentChanged() } } }
    /// 图标的颜色；nil 随文字。
    public var iconColor: NSColor? { didSet { refresh() } }
    public var isOpen = false { didSet { if isOpen != oldValue { refresh() } } }
    public override var title: String { didSet { if title != oldValue { contentChanged() } } }

    private let maxTitleWidth: CGFloat
    private static let font = UDNSFont.font(11.5)

    public init(_ title: String = "", systemImage: String? = nil, maxTitleWidth: CGFloat = 190) {
        self.systemImage = systemImage
        self.maxTitleWidth = maxTitleWidth
        super.init()
        self.title = title
        allowTextCompression()
        widthAnchor.constraint(greaterThanOrEqualToConstant: UDAgentComposerLayout.controlHeight).isActive = true
    }

    private var iconWidth: CGFloat { systemImage == nil ? 0 : 14 }
    private var titleWidth: CGFloat { min(UDPanelNativeStyle.textWidth(title, font: Self.font), maxTitleWidth) }

    override var contentSize: CGSize {
        let parts = [iconWidth, titleWidth, 9].filter { $0 > 0 }
        return CGSize(width: ceil(parts.reduce(12, +) + CGFloat(parts.count - 1) * 5), height: UDAgentComposerLayout.controlHeight)
    }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: 7) }

    override func drawContent() {
        if isOpen || showsHover { UDNativeDrawing.fill(shapePath, NSColor(isOpen ? UD.uw06 : UD.uw04)) }
        let color = isOpen || showsHover ? UDNSColor.text : UDNSColor.text2, midY = bounds.midY
        // 窄到放不下几个字时只画图标，居中。
        let textWidth = bounds.width - 26 - (systemImage == nil ? 0 : iconWidth + 5)
        let showsText = titleWidth == 0 || textWidth + 1 >= min(titleWidth, 24)
        guard showsText || systemImage == nil else {
            if let systemImage { UDNativeDrawing.symbol(systemImage, size: 11.5, weight: .regular, color: iconColor ?? color, center: CGPoint(x: bounds.midX, y: midY)) }
            return
        }
        var x: CGFloat = 6
        if let systemImage {
            UDNativeDrawing.symbol(systemImage, size: 11.5, weight: .regular, color: iconColor ?? color, center: CGPoint(x: leadingX(x, width: iconWidth) + iconWidth / 2, y: midY))
            x += iconWidth + 5
        }
        if titleWidth > 0 {
            let width = min(titleWidth, max(bounds.width - x - 20, 0).rounded(.up))
            UDPanelNativeStyle.drawSingleLine(title, font: Self.font, color: color, x: leadingX(x, width: width), width: width, centerY: midY, lineBreakMode: .byTruncatingMiddle)
        }
        UDNativeDrawing.symbol(isOpen ? "chevron.up" : "chevron.down", size: 8, weight: .semibold, color: UDNSColor.text4,
                               center: CGPoint(x: leadingX(bounds.width - 15, width: 9) + 4.5, y: midY))
    }
}

/// 模型下拉，对应 `UDComposerModelMenu`：点开是可搜索、按服务分组的列表。
public final class UDComposerModelMenuView: NSView {
    public struct State {
        public var label: String
        public var help: String
        public var groups: [UDModelPickerGroup]
        public var selection: String?
        public var isRefreshing: Bool

        public init(label: String, help: String, groups: [UDModelPickerGroup], selection: String?, isRefreshing: Bool = false) {
            self.label = label
            self.help = help
            self.groups = groups
            self.selection = selection
            self.isRefreshing = isRefreshing
        }
    }

    /// 开着的时候改也跟着变（列表刷新完了、出错了）。
    public var state: State { didSet { apply() } }
    /// 每次展开时调，借机刷新过期的列表。
    public var onOpen: () -> Void = {}
    /// 不给就没有刷新钮。
    public var onRefresh: (() -> Void)?
    public var actions: [UDModelPickerAction] = []
    public var onSelect: (UDModelPickerItem) -> Void = { _ in }

    let button = UDComposerGhostButton(maxTitleWidth: 170)
    private weak var picker: UDModelPickerView?
    private lazy var panel = UDDropdownPanel(width: 300) { [weak self] panel in
        guard let self else { return NSView() }
        let picker = UDModelPickerView(onRefresh: onRefresh, actions: actions, onSelect: { [weak self] in self?.onSelect($0) }, close: { panel.close() })
        picker.show(state)
        self.picker = picker
        return picker
    }

    public init(state: State) {
        self.state = state
        super.init(frame: .zero)
        udPin(button)
        // 模型名先让位，再轮到思考深度。
        button.setContentCompressionResistancePriority(.init(470), for: .horizontal)
        button.onPress = { [weak self] in
            guard let self else { return }
            panel.toggle(from: button)
        }
        panel.onOpenChange = { [weak self] open in
            self?.button.isOpen = open
            if open { self?.onOpen() }
        }
        apply()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private func apply() {
        button.title = state.label
        button.toolTip = state.help
        button.setAccessibilityLabel(String(localized: "模型", bundle: ModuleBundle.bundle, comment: "模型选择器的读屏标签"))
        button.setAccessibilityValue(state.label)
        picker?.show(state)
    }
}

/// 模型列表浮层：搜索框（带刷新）、分组列表、动作行。↑↓ 移动、↩ 选中。
final class UDModelPickerView: NSView {
    let search = UDSearchFieldView(placeholder: String(localized: "搜索模型或服务商", bundle: ModuleBundle.bundle))
    let coordinator = UDModelPickerNativeList.Coordinator()
    private let controller = UDModelPickerController()
    private let keys = UDModelPickerKeyMonitor.MonitorView()
    private var refresh: UDRefreshButtonView?
    private var state: UDComposerModelMenuView.State?
    private let list: NSView
    private lazy var listHeight = list.heightAnchor.constraint(equalToConstant: 0)
    private var accent: UDObservation?

    init(onRefresh: (() -> Void)?, actions: [UDModelPickerAction], onSelect: @escaping (UDModelPickerItem) -> Void, close: @escaping () -> Void) {
        list = coordinator.makeScrollView()
        super.init(frame: .zero)
        controller.listCoordinator = coordinator
        coordinator.onSelect = onSelect
        coordinator.dismiss = close
        search.showsHotkeyChip = false
        search.showsFocusRing = false
        search.onChange = { [weak self] _ in self?.apply() }
        keys.onKey = { [weak self] in self?.controller.handleKey($0) ?? false }
        addSubview(keys)

        let head = NSStackView(views: [search])
        head.spacing = 6
        if let onRefresh {
            let button = UDRefreshButtonView(side: 26, accessibilityName: String(localized: "刷新模型列表", bundle: ModuleBundle.bundle), onPress: onRefresh)
            button.toolTip = String(localized: "重新获取模型列表", bundle: ModuleBundle.bundle)
            head.addArrangedSubview(button)
            refresh = button
        }
        let column = UDColumnView([head, list], spacing: 4)
        if !actions.isEmpty {
            let rule = UDSurfaceView(radius: 0, fill: { UDNSColor.border })
            rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
            column.addFullWidth(rule)
            for action in actions {
                column.addFullWidth(UDPanelActionView(action.title, systemImage: action.systemImage) {
                    close()
                    action.action()
                })
            }
        }
        listHeight.priority = .init(480)
        listHeight.isActive = true
        udPin(column, insets: NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4))
        accent = UDObservation { [weak self] in
            _ = AccentState.shared.selected
            self?.apply()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ state: UDComposerModelMenuView.State) {
        self.state = state
        refresh?.isRefreshing = state.isRefreshing
        apply()
    }

    override func layout() {
        super.layout()
        apply()
    }

    private func apply() {
        guard let state else { return }
        let width = list.bounds.width > 0 ? list.bounds.width : 292
        let snapshot = controller.snapshot(groups: state.groups, query: search.text)
        coordinator.apply(snapshot: snapshot, selection: state.selection, width: width, accent: AccentState.shared.selected)
        let height = min(snapshot.metrics(forWidth: width).total, UDModelPicker.listMaxHeight)
        if listHeight.constant != height { listHeight.constant = height }
    }
}

/// 思考深度下拉，对应 `UDComposerEffortMenu`。放不下时只剩图标。
public final class UDComposerEffortMenuView: NSView {
    public var options: [UDEffortOption] { didSet { if options != oldValue { apply() } } }
    public var selection: String? { didSet { if selection != oldValue { apply() } } }
    public var onSelect: (String?) -> Void = { _ in }

    let button = UDComposerGhostButton(systemImage: "brain")
    private lazy var dropdown = UDDropdownMenu(width: 168, head: String(localized: "思考深度", bundle: ModuleBundle.bundle)) { [weak self] in
        guard let self else { return [] }
        return options.map { option in UDMenuItem(label: option.label, active: option.value == self.selection, action: { self.onSelect(option.value) }) }
    }

    public init(options: [UDEffortOption], selection: String?) {
        self.options = options
        self.selection = selection
        super.init(frame: .zero)
        udPin(button)
        button.setContentCompressionResistancePriority(.init(475), for: .horizontal)
        button.onPress = { [weak self] in
            guard let self else { return }
            dropdown.toggle(from: button)
        }
        dropdown.onOpenChange = { [weak self] in self?.button.isOpen = $0 }
        apply()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private func apply() {
        let current = options.first { $0.value == selection }?.label ?? String(localized: "默认", bundle: ModuleBundle.bundle, comment: "思考深度：交给模型的默认档")
        // 默认档不写字，只有一个淡的图标。
        button.title = selection == nil ? "" : current
        button.iconColor = selection == nil ? UDNSColor.text3 : NSColor(UD.aiAccent)
        button.toolTip = String(localized: "思考深度：\(current)", bundle: ModuleBundle.bundle)
        button.setAccessibilityLabel(String(localized: "思考深度", bundle: ModuleBundle.bundle))
        button.setAccessibilityValue(current)
    }
}
#endif
