#if canImport(AppKit)
import AppKit
import SwiftUI

/// `UDMenu` 的 AppKit 版：菜单卡片本身。一般不直接用，用 `UDDropdownMenu` 或 `UDPickerView`。
public final class UDMenuView: NSView {
    public let width: CGFloat
    public let head: String?
    public let maxHeight: CGFloat?
    public var items: [UDMenuItem] { didSet { apply() } }
    /// 选了一项之后。
    var onDismiss: () -> Void = {}

    private static let padding: CGFloat = 4
    private static let headFont = UDNSFont.font(10.5)
    private let list = UDMenuListController()
    private let scroll: UDPanelNativeScrollView
    private var payload: UDMenuPayload

    public init(width: CGFloat = 200, head: String? = nil, maxHeight: CGFloat? = UDMenu.defaultMaxHeight, items: [UDMenuItem]) {
        self.width = width
        self.head = head
        self.maxHeight = maxHeight
        self.items = items
        payload = UDMenuPayload(items: items)
        scroll = list.makeScrollView()
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        list.dismiss = { [weak self] in self?.onDismiss() }
        addSubview(scroll)
        UDAccentRefresh.shared.add(self)
        setFrameSize(size())
        apply()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    private func apply() {
        payload = UDMenuPayload(items: items)
        list.apply(payload: payload, width: width - Self.padding * 2, accent: AccentState.shared.selected)
    }

    func connect(_ router: UDPanelKeyRouter) {
        scroll.syncKeyRouter(router) { [weak self] in self?.list.handleKey($0) ?? false }
    }

    private var headHeight: CGFloat {
        head == nil ? 0 : 10 + UDPanelNativeStyle.singleLineHeight(Self.headFont)
    }

    /// 限高后的整块尺寸：项多时列表内滚，标题不滚。
    func size(available: CGFloat? = nil) -> CGSize {
        let natural = payload.metrics(forWidth: width - Self.padding * 2).total
        let chrome = headHeight + Self.padding * 2
        let cap = UDPanelListCap.cap(maxHeight ?? .greatestFiniteMagnitude, available: available, chrome: chrome)
        return CGSize(width: width, height: chrome + min(natural, cap))
    }

    public override var isFlipped: Bool { true }

    public override func layout() {
        super.layout()
        let top = Self.padding + headHeight
        scroll.frame = CGRect(x: Self.padding, y: top, width: bounds.width - Self.padding * 2,
                              height: max(bounds.height - top - Self.padding, 0))
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        let edge = UDNativeDrawing.roundedPath(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 8.5)
        UDNativeDrawing.fill(UDNativeDrawing.roundedPath(bounds, radius: 9), NSColor(UD.overlay))
        UDNativeDrawing.stroke(edge, NSColor(UD.border), width: 1)
        guard let head else { return }
        let height = UDPanelNativeStyle.singleLineHeight(Self.headFont)
        UDPanelNativeStyle.drawSingleLine(head.uppercased(), font: Self.headFont, color: NSColor(UD.text4), x: 12,
                                          width: bounds.width - 24, centerY: Self.padding + 4 + height / 2)
    }
}

/// `UDDropdown` 的 AppKit 版：把菜单挂到任意按钮上。
///
/// ```swift
/// let menu = UDDropdownMenu(width: 184) { [UDMenuItem(label: "重命名") { … }, .divider(), …] }
/// button.onPress = { [weak button] in button.map(menu.toggle(from:)) }
/// ```
///
/// 菜单每次展开时现取，开着时 `items` 读到的 `@Observable` 属性变了也跟着变；`↑ ↓ ↩` 可选、ESC 和点外面收起。锚点离开窗口时自动收起。
@MainActor
public final class UDDropdownMenu {
    public var width: CGFloat
    public var head: String?
    public var items: () -> [UDMenuItem]
    /// 展开 / 收起。
    public var onOpenChange: ((Bool) -> Void)?
    public var isOpen: Bool { host.isPresented }

    private let host = UDPanelHost()
    private var tracker: UDPanelAnchorTracker?
    private var observation: UDObservation?

    /// - Parameter alignment: `.leading` 和按钮左边对齐、向右展开；按钮贴着右边（设置行行尾）时用 `.trailing`。
    ///   离屏幕边缘太近时会自动推回屏幕内。
    public init(width: CGFloat = 200, head: String? = nil, alignment: UDPanelAlignment = .leading,
                items: @escaping () -> [UDMenuItem]) {
        self.width = width
        self.head = head
        self.items = items
        host.alignment = alignment
        host.onRequestDismiss = { [weak self] in self?.close() }
    }

    isolated deinit { close() }

    public func toggle(from anchor: NSView) {
        isOpen ? close() : open(from: anchor)
    }

    public func open(from anchor: NSView) {
        guard !isOpen, anchor.window != nil else { return }
        let menu = UDMenuView(width: width, head: head, items: items())
        menu.onDismiss = { [weak self] in self?.close() }
        menu.connect(host.keyRouter)
        host.anchor = anchor
        let surface = UDPanelSurface(content: menu, cornerRadius: 9)
        host.present { available in
            let size = menu.size(available: available)
            return (surface, NSSize(width: size.width + UDPanelHost.inset * 2, height: size.height + UDPanelHost.inset * 2))
        }
        guard isOpen else { return }
        // 展开时才去读的内容（标签、分支）读到后，开着的菜单跟着变。
        observation = UDObservation { [weak self, weak menu] in
            guard let self, let menu else { return }
            menu.items = items()
            host.contentSizeChanged(menu.size(available: host.availableHeight))
        }
        tracker = UDPanelAnchorTracker(anchor, onMove: { [weak self] in self?.host.reposition() }, onLeave: { [weak self] in self?.close() })
        onOpenChange?(true)
    }

    public func close() {
        guard isOpen else { return }
        observation = nil
        host.close()
        tracker = nil
        onOpenChange?(false)
    }
}

/// 浮层内容的底：四周留白里画落影（同 `udShadow(.md)`）。
final class UDPanelSurface: NSView {
    private let content: NSView
    private let shadowLayer = CALayer()
    private let cornerRadius: CGFloat

    init(content: NSView, cornerRadius: CGFloat) {
        self.content = content
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        shadowLayer.shadowColor = .black
        layer?.addSublayer(shadowLayer)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        content.frame = bounds.insetBy(dx: UDPanelHost.inset, dy: UDPanelHost.inset)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowLayer.frame = content.frame
        shadowLayer.shadowPath = UDNativeDrawing.roundedPath(shadowLayer.bounds, radius: cornerRadius)
        shadowLayer.shadowRadius = 12
        shadowLayer.shadowOffset = CGSize(width: 0, height: -8)
        shadowLayer.shadowOpacity = isDark ? 0.42 : 0.12
        CATransaction.commit()
    }

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// `UDSettingsPicker` 的 AppKit 版：点开一列选项选一个。
///
/// 代码里给 `selection` 赋值不触发 `onChange`；选当前这一项也不触发。
public final class UDPickerView<Value: Hashable>: UDNativeButton {
    public typealias Option = (value: Value, label: String)

    public var selection: Value { didSet { if selection != oldValue { contentChanged() } } }
    public var options: [Option] { didSet { contentChanged() } }
    /// 没有选中项时显示的浅色提示。
    public var placeholder: String { didSet { contentChanged() } }
    /// 用户选了另一项。
    public var onChange: ((Value) -> Void)?
    /// 按钮上显示的字和菜单里的不一样时用（工具条上只写「空白」）。
    public var buttonLabel: ((Value) -> String)? { didSet { contentChanged() } }
    /// 按钮上文字的颜色；默认正文色。
    public var labelColor: NSColor? { didSet { refresh() } }
    /// 菜单顶上的一行说明。
    public var menuHead: String? { get { dropdown.head } set { dropdown.head = newValue } }

    private let dropdown: UDDropdownMenu
    private let visualHeight: CGFloat
    /// 工具条里的矮按钮（低于 28）用小一号的字和间距。
    private var isSmall: Bool { visualHeight < 28 }
    private var labelFont: NSFont { isSmall ? UDNSFont.font(11.5) : UDTextStyle.body.nsFont }
    private var padding: CGFloat { isSmall ? 8 : 10 }
    private var spacing: CGFloat { isSmall ? 4 : 8 }

    /// - Parameters:
    ///   - menuAlignment: 默认向右展开；放在设置行行尾时传 `.trailing`。
    ///   - height: 和输入框排在一起时传 34，同一行控件等高。
    ///   - fillsWidth: 允许被约束拉宽；默认抱紧内容。
    public init(selection: Value, options: [Option], placeholder: String = "", menuWidth: CGFloat = 200,
                menuAlignment: UDPanelAlignment = .leading, height: CGFloat = 28, fillsWidth: Bool = false,
                accessibilityName: String? = nil, onChange: ((Value) -> Void)? = nil) {
        self.selection = selection
        self.options = options
        self.placeholder = placeholder
        self.visualHeight = height
        self.onChange = onChange
        dropdown = UDDropdownMenu(width: menuWidth, alignment: menuAlignment) { [] }
        super.init()
        dropdown.items = { [weak self] in self?.menuItems ?? [] }
        dropdown.onOpenChange = { [weak self] _ in self?.refresh() }
        onPress = { [weak self] in
            guard let self else { return }
            dropdown.toggle(from: self)
        }
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(accessibilityName)
        allowTextCompression()
        if fillsWidth { setContentHuggingPriority(.init(1), for: .horizontal) }
    }

    private var menuItems: [UDMenuItem] {
        options.enumerated().map { index, option in
            UDMenuItem(key: "\(index)", label: option.label, active: option.value == selection) { [weak self] in
                guard let self, option.value != selection else { return }
                selection = option.value
                onChange?(option.value)
            }
        }
    }

    private var selectedLabel: String? { options.first { $0.value == selection }?.label }
    private var currentLabel: String { buttonLabel?(selection) ?? selectedLabel ?? placeholder }

    public override func accessibilityValue() -> Any? { selectedLabel ?? placeholder }

    private var chevronSize: CGSize { UDNativeDrawing.symbolSize("chevron.up.chevron.down", size: 9, weight: .semibold) }

    override var contentSize: CGSize {
        // 带小数的宽度按像素取整后会比文字窄，短文字就只剩省略号。
        CGSize(width: (UDPanelNativeStyle.textWidth(currentLabel, font: labelFont) + spacing + chevronSize.width + padding * 2).rounded(.up),
               height: visualHeight)
    }

    override var contentOpacity: CGFloat { isEnabled ? 1 : UDPlainButtonStyle.disabledOpacity }

    private var visualRect: CGRect { CGRect(x: 0, y: bounds.midY - visualHeight / 2, width: bounds.width, height: visualHeight) }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(visualRect, radius: isSmall ? UD.Radius.sm : 7) }

    override func drawContent() {
        UDNativeDrawing.fill(shapePath, NSColor(dropdown.isOpen || showsHover ? UD.button2Hover : UD.button2))
        let chevron = chevronSize.width
        let width = max(bounds.width - padding * 2 - spacing - chevron, 0)
        UDPanelNativeStyle.drawSingleLine(currentLabel, font: labelFont, color: labelColor ?? NSColor(selectedLabel == nil ? UD.text3 : UD.text),
                                          x: leadingX(padding, width: width), width: width, centerY: bounds.midY,
                                          alignment: isRTL ? .right : .left)
        UDNativeDrawing.symbol("chevron.up.chevron.down", size: 9, weight: .semibold, color: NSColor(UD.text3),
                               center: CGPoint(x: leadingX(bounds.width - padding - chevron, width: chevron) + chevron / 2,
                                               y: bounds.midY))
    }
}
#endif
