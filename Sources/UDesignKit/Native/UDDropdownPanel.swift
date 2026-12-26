#if canImport(AppKit)
import AppKit
import SwiftUI

/// 从按钮下面展开的面板，里面放任意 AppKit 内容（搜索框 + 列表 + 动作行）；只要一列菜单项时用 `UDDropdownMenu`。
///
/// ```swift
/// let panel = UDDropdownPanel(width: 320) { panel in PickerView(onPick: { panel.close(); open($0) }) }
/// button.onPress = { [weak button] in button.map(panel.toggle(from:)) }
/// ```
///
/// 内容每次展开时现建，宽度固定、高度贴内容；下面放不下时限高，内容里该压矮的部分（列表）把高度约束的优先级
/// 设在 480 左右。展开期间内容变高变矮，面板跟着变。第一个输入框自动聚焦；ESC 和点外面收起。
@MainActor
public final class UDDropdownPanel {
    public let width: CGFloat
    public var onOpenChange: ((Bool) -> Void)?
    public var isOpen: Bool { host.isPresented }

    private let content: (UDDropdownPanel) -> NSView
    private let host = UDPanelHost()
    private var anchorTracker: UDPanelAnchorTracker?

    /// - Parameter becomesKey: 面板里有输入框时要能接键盘；纯点选的面板传 `false`，焦点留在原窗口。
    public init(width: CGFloat, alignment: UDPanelAlignment = .leading, becomesKey: Bool = true, content: @escaping (UDDropdownPanel) -> NSView) {
        self.width = width
        self.content = content
        host.alignment = alignment
        host.becomesKey = becomesKey
        host.onRequestDismiss = { [weak self] in self?.close() }
    }

    isolated deinit { close() }

    public func toggle(from anchor: NSView) { isOpen ? close() : open(from: anchor) }

    public func open(from anchor: NSView) {
        guard !isOpen, anchor.window != nil else { return }
        let card = UDPanelCard(content: content(self), width: width)
        host.anchor = anchor
        let surface = UDPanelSurface(content: card, cornerRadius: UDPanelCard.radius)
        host.present { available in
            card.maxHeight = available
            let height = card.fittingSize.height
            return (surface, NSSize(width: width + UDPanelHost.inset * 2, height: height + UDPanelHost.inset * 2))
        }
        guard isOpen else { return }
        card.onHeightChange = { [weak self] height in
            guard let self else { return }
            host.contentSizeChanged(CGSize(width: width, height: height))
        }
        anchorTracker = UDPanelAnchorTracker(anchor, onMove: { [weak self] in self?.host.reposition() }, onLeave: { [weak self] in self?.close() })
        onOpenChange?(true)
    }

    public func close() {
        guard isOpen else { return }
        host.close()
        anchorTracker = nil
        onOpenChange?(false)
    }
}

/// 锚点移动、窗口改大小时回调 `onMove`；锚点离开窗口时回调 `onLeave`，靠放在它里面的一个看不见的视图得知。
@MainActor
final class UDPanelAnchorTracker {
    private let view: PassthroughAnchorView
    private var observers: [NSObjectProtocol] = []

    init(_ anchor: NSView, onMove: @escaping @MainActor () -> Void, onLeave: @escaping @MainActor () -> Void) {
        view = PassthroughAnchorView(frame: anchor.bounds)
        view.autoresizingMask = [.width, .height]
        anchor.addSubview(view)
        anchor.postsFrameChangedNotifications = true
        for (name, object) in [(NSView.frameDidChangeNotification, anchor as AnyObject), (NSWindow.didResizeNotification, anchor.window as AnyObject)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { _ in
                MainActor.assumeIsolated { onMove() }
            })
        }
        view.onMoveToWindow = { [weak view] in if view?.window == nil { onLeave() } }
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        view.onMoveToWindow = nil
        view.removeFromSuperview()
    }
}

/// 面板的卡片：浮层底、1pt 描边、裁圆角；内容变了把新高度报出去。
private final class UDPanelCard: NSView {
    static let radius: CGFloat = 9
    var onHeightChange: ((CGFloat) -> Void)?
    var maxHeight: CGFloat? {
        didSet {
            limit.constant = maxHeight ?? 10_000
            limit.isActive = maxHeight != nil
        }
    }

    private let body: NSView
    private lazy var limit = body.heightAnchor.constraint(lessThanOrEqualToConstant: 10_000)
    private var reported: CGFloat = 0

    init(content: NSView, width: CGFloat) {
        body = content
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        wantsLayer = true
        layer?.cornerRadius = Self.radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: leadingAnchor), body.topAnchor.constraint(equalTo: topAnchor),
            body.widthAnchor.constraint(equalToConstant: width),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { body.fittingSize }

    /// 卡片的大小由面板给，内容按自己的高度排；两者不一致就请面板跟上。放到下一轮，不在布局途中改窗口。
    override func layout() {
        super.layout()
        let height = body.frame.height
        guard abs(height - bounds.height) > 0.5, height != reported else { return }
        reported = height
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            reported = 0
            onHeightChange?(body.frame.height)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        UDNativeDrawing.fill(UDNativeDrawing.roundedPath(bounds, radius: Self.radius), NSColor(UD.overlay))
        UDNativeDrawing.stroke(UDNativeDrawing.roundedPath(bounds.insetBy(dx: 0.5, dy: 0.5), radius: Self.radius - 0.5), NSColor(UD.border), width: 1)
    }
}

/// 工具栏、标题栏里展开面板的触发器：图标 + 文字（可带次要文字和键帽）+ 箭头，平时没有底，悬停或展开时才有。
public final class UDDropdownTriggerView: UDNativeButton {
    public var systemImage: String { didSet { if systemImage != oldValue { contentChanged() } } }
    /// 紧跟标题的次要文字（「↑2 ↓1」）。
    public var detail: String? { didSet { if detail != oldValue { contentChanged() } } }
    public var titleColor: NSColor { didSet { refresh() } }
    /// 面板开着时保持高亮、箭头朝上。
    public var isOpen = false { didSet { if isOpen != oldValue { refresh() } } }

    private let titleFont: NSFont
    private let shortcut: String?
    private static let detailFont = UDNSFont.mono(10.5)
    private static let keyFont = UDNSFont.mono(10.5)
    private static let height: CGFloat = 28
    private static let padding = UD.Space.sm
    private static let gap = UD.Space.xs

    public init(_ title: String = "", systemImage: String, style: UDTextStyle = .emphasis, titleColor: NSColor = UDNSColor.text, shortcut: String? = nil,
                onPress: (() -> Void)? = nil) {
        self.systemImage = systemImage
        self.titleColor = titleColor
        self.shortcut = shortcut.map(UFormat.shortcut)
        titleFont = style.nsFont
        super.init()
        self.title = title
        self.onPress = onPress
        setAccessibilityRole(.button)
        allowTextCompression()
    }

    public override var title: String { didSet { if title != oldValue { contentChanged() } } }

    private var iconSize: CGSize { UDNativeDrawing.symbolSize(systemImage, size: 12, weight: .regular) }
    private var detailWidth: CGFloat { detail.map { UDPanelNativeStyle.textWidth($0, font: Self.detailFont) + Self.gap } ?? 0 }
    private var keyWidth: CGFloat { shortcut.map { max(UDPanelNativeStyle.textWidth($0, font: Self.keyFont) + 10, 18) + Self.gap + 2 } ?? 0 }
    private static let chevron: CGFloat = 10
    private var fixedWidth: CGFloat { Self.padding * 2 + iconSize.width + Self.gap + detailWidth + Self.gap + Self.chevron + keyWidth }

    override var contentSize: CGSize {
        CGSize(width: (fixedWidth + UDPanelNativeStyle.textWidth(title, font: titleFont)).rounded(.up), height: Self.height)
    }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: UD.Radius.sm) }

    override func drawContent() {
        if showsHover || isOpen { UDNativeDrawing.fill(shapePath, NSColor(UD.panelHover)) }
        let midY = bounds.midY, muted = NSColor(UD.text3)
        var x = Self.padding
        func center(_ width: CGFloat) -> CGPoint { CGPoint(x: leadingX(x, width: width) + width / 2, y: midY) }
        UDNativeDrawing.symbol(systemImage, size: 12, weight: .regular, color: muted, center: center(iconSize.width))
        x += iconSize.width + Self.gap
        let natural = UDPanelNativeStyle.textWidth(title, font: titleFont)
        let width = min(natural, max(bounds.width - fixedWidth, 0).rounded(.up))
        UDPanelNativeStyle.drawSingleLine(title, font: titleFont, color: titleColor, x: leadingX(x, width: width), width: width, centerY: midY)
        x += width
        if let detail {
            x += Self.gap
            let width = detailWidth - Self.gap
            UDPanelNativeStyle.drawSingleLine(detail, font: Self.detailFont, color: muted, x: leadingX(x, width: width), width: width, centerY: midY)
            x += width
        }
        x += Self.gap
        UDNativeDrawing.symbol(isOpen ? "chevron.up" : "chevron.down", size: 9, weight: .semibold, color: muted, center: center(Self.chevron))
        x += Self.chevron
        guard let shortcut else { return }
        x += Self.gap + 2
        let capWidth = keyWidth - Self.gap - 2
        let cap = CGRect(x: leadingX(x, width: capWidth), y: midY - 10, width: capWidth, height: 20)
        UDNativeDrawing.fill(UDNativeDrawing.roundedPath(cap, radius: UD.Radius.xs), NSColor(UD.uw03))
        UDPanelNativeStyle.drawSingleLine(shortcut, font: Self.keyFont, color: NSColor(UD.text2), x: cap.minX, width: capWidth, centerY: midY, alignment: .center)
    }
}

/// 面板里的一行动作（「添加仓库…  ⌘O」），与菜单项同款。
public final class UDPanelActionView: UDNativeButton {
    private let systemImage: String
    private let shortcut: String?
    private static let font = UDTextStyle.body.nsFont
    private static let keyFont = UDNSFont.mono(10)

    public init(_ title: String, systemImage: String, shortcut: String? = nil, onPress: (() -> Void)? = nil) {
        self.systemImage = systemImage
        self.shortcut = shortcut.map(UFormat.shortcut)
        super.init()
        self.title = title
        self.onPress = onPress
        setContentHuggingPriority(.init(1), for: .horizontal)
        allowTextCompression()
    }

    override var contentSize: CGSize { CGSize(width: UDPanelNativeStyle.textWidth(title, font: Self.font) + 80, height: 30) }
    override var contentOpacity: CGFloat { isEnabled ? 1 : UDPlainButtonStyle.disabledOpacity }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: UD.Radius.sm) }

    override func drawContent() {
        if showsHover { UDNativeDrawing.fill(shapePath, NSColor(UD.rowHover)) }
        let midY = bounds.midY
        UDNativeDrawing.symbol(systemImage, size: 12, weight: .regular, color: NSColor(UD.text2), center: CGPoint(x: leadingX(9, width: 14) + 7, y: midY))
        var trailing: CGFloat = 9
        if let shortcut {
            let width = UDPanelNativeStyle.textWidth(shortcut, font: Self.keyFont)
            UDPanelNativeStyle.drawSingleLine(shortcut, font: Self.keyFont, color: NSColor(UD.text4), x: leadingX(bounds.width - trailing - width, width: width),
                                              width: width, centerY: midY)
            trailing += width + 8
        }
        let width = max(bounds.width - 31 - trailing, 0)
        UDPanelNativeStyle.drawSingleLine(title, font: Self.font, color: NSColor(UD.text2), x: leadingX(31, width: width), width: width, centerY: midY,
                                          alignment: isRTL ? .right : .left)
    }
}
#endif
