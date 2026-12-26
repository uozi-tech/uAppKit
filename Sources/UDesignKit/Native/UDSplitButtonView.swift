#if canImport(AppKit)
import AppKit
import SwiftUI

/// 主动作 + 右侧下拉的组合按钮（工具栏的「拉取 ▾」）：左半边直接执行，右半边展开菜单。
///
/// ```swift
/// let sync = UDSplitButtonView("获取", systemImage: "arrow.triangle.2.circlepath", menuTitle: "更多同步操作") { items() }
/// sync.onPress = { fetch() }
/// ```
public final class UDSplitButtonView: NSView {
    public var title: String {
        get { main.title }
        set { main.title = newValue }
    }
    public var systemImage: String {
        get { main.systemImage }
        set { main.systemImage = newValue }
    }
    /// 图标原地旋转（正在进行）。「减弱动态效果」打开时不转。
    public var isSpinning: Bool {
        get { main.isSpinning }
        set { main.isSpinning = newValue }
    }
    /// 只管左半边；菜单始终可以展开。
    public var isEnabled: Bool {
        get { main.isEnabled }
        set { main.isEnabled = newValue }
    }
    public var onPress: (() -> Void)? {
        get { main.onPress }
        set { main.onPress = newValue }
    }
    public override var toolTip: String? {
        get { main.toolTip }
        set { main.toolTip = newValue }
    }

    private let main: UDSplitMainButton
    private let chevron: UDSplitMenuButton
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }

    /// - Parameter menuTitle: 下拉那一半的读屏名字。
    public init(_ title: String, systemImage: String, menuTitle: String, menuWidth: CGFloat = 220, height: CGFloat = 26, items: @escaping () -> [UDMenuItem]) {
        main = UDSplitMainButton(title, systemImage: systemImage, height: height)
        chevron = UDSplitMenuButton(menuTitle, menuWidth: menuWidth, height: height, items: items)
        super.init(frame: .zero)
        wantsLayer = true
        embed(UDDialogStack.row([main, chevron], spacing: 1))
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    public override var mouseDownCanMoveWindow: Bool { false }
    public override func mouseEntered(with event: NSEvent) { isHovering = true }
    public override func mouseExited(with event: NSEvent) { isHovering = false }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        UDNativeDrawing.fill(UDNativeDrawing.roundedPath(bounds, radius: UD.Radius.sm), NSColor(isHovering ? UD.panelHover : UD.uw03))
        UDNativeDrawing.fill(CGPath(rect: CGRect(x: main.frame.maxX, y: bounds.midY - 7, width: 1, height: 14), transform: nil), NSColor(UD.border))
    }
}

private final class UDSplitMainButton: UDNativeButton {
    var systemImage: String { didSet { if systemImage != oldValue { showIcon() } } }
    var isSpinning = false { didSet { if isSpinning != oldValue { spin() } } }

    private let height: CGFloat
    private let icon = UDPassthroughImageView()
    private static let font = UDNSFont.font(12, weight: .medium)
    private static let iconWidth: CGFloat = 14

    init(_ title: String, systemImage: String, height: CGFloat) {
        self.systemImage = systemImage
        self.height = height
        super.init()
        icon.symbolConfiguration = .init(pointSize: 11.5, weight: .medium)
        icon.imageScaling = .scaleNone
        icon.setAccessibilityElement(false)
        addSubview(icon)
        self.title = title
        allowTextCompression()
        showIcon()
    }

    override var title: String { didSet { if title != oldValue { contentChanged() } } }
    override var isEnabled: Bool { didSet { refresh() } }

    private var ink: NSColor { NSColor(isEnabled ? UD.text2 : UD.text4) }

    private func showIcon() {
        icon.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
        icon.contentTintColor = ink
    }

    private func spin() {
        guard isSpinning, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, #available(macOS 15.0, *) else {
            // 直接停住：转完当前这一圈时图标可能已经换成别的了。
            icon.removeAllSymbolEffects(animated: false)
            return
        }
        icon.addSymbolEffect(.rotate, options: .repeat(.continuous))
    }

    override func refresh() {
        super.refresh()
        icon.contentTintColor = ink
    }

    override func layout() {
        super.layout()
        icon.frame = CGRect(x: leadingX(UD.Space.sm, width: Self.iconWidth), y: 0, width: Self.iconWidth, height: bounds.height)
    }

    override var contentSize: CGSize {
        CGSize(width: UD.Space.sm + Self.iconWidth + UD.Space.xs + UDPanelNativeStyle.textWidth(title, font: Self.font) + UD.Space.xs, height: height)
    }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: UD.Radius.sm) }

    override func drawContent() {
        let start = UD.Space.sm + Self.iconWidth + UD.Space.xs
        let width = max(bounds.width - start - UD.Space.xs, 0)
        UDPanelNativeStyle.drawSingleLine(title, font: Self.font, color: ink, x: leadingX(start, width: width), width: width, centerY: bounds.midY,
                                          alignment: isRTL ? .right : .left)
    }
}

private final class UDSplitMenuButton: UDNativeButton {
    private let dropdown: UDDropdownMenu
    private let height: CGFloat

    init(_ title: String, menuWidth: CGFloat, height: CGFloat, items: @escaping () -> [UDMenuItem]) {
        dropdown = UDDropdownMenu(width: menuWidth, alignment: .trailing, items: items)
        self.height = height
        super.init()
        setAccessibilityLabel(title)
        setAccessibilityRole(.menuButton)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        dropdown.onOpenChange = { [weak self] _ in self?.refresh() }
        onPress = { [weak self] in
            guard let self else { return }
            dropdown.toggle(from: self)
        }
    }

    override var contentSize: CGSize { CGSize(width: 22, height: height) }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: UD.Radius.sm) }

    override func drawContent() {
        UDNativeDrawing.symbol(dropdown.isOpen ? "chevron.up" : "chevron.down", size: 9, weight: .semibold, color: NSColor(UD.text3),
                               center: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

private final class UDPassthroughImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
