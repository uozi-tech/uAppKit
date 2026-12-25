#if canImport(AppKit)
import AppKit
import SwiftUI

/// 两态控件的共同部分：`isOn` 与 `onChange`。
///
/// 代码里给 `isOn` 赋值只更新界面，不触发 `onChange`；只有用户操作才触发。
/// 对辅助功能是系统复选框，读得出开 / 关。
public class UDTwoStateButton: UDNativeButton {
    /// 用户切换之后，参数是新值。
    public var onChange: ((Bool) -> Void)?

    public var isOn: Bool {
        get { state == .on }
        set {
            guard newValue != isOn else { return }
            state = newValue ? .on : .off
            stateChanged()
        }
    }

    init(isOn: Bool, onChange: ((Bool) -> Void)?) {
        super.init(type: .switch)
        state = isOn ? .on : .off
        self.onChange = onChange
        setAccessibilityRole(.checkBox)
    }

    public override func accessibilityValue() -> Any? { isOn ? 1 : 0 }

    /// `isOn` 变了（代码或用户）。
    func stateChanged() { refresh() }

    // 点击时 `NSButton` 已经把 `state` 翻过来，再发动作。
    override func didPress() {
        stateChanged()
        super.didPress()
        onChange?(isOn)
    }
}

/// `UDToggle` 的 AppKit 版：40×24 拨动开关。
/// 开关旁边的文字不归它管，VoiceOver 名字用 `setAccessibilityLabel(_:)` 或 `accessibilityName` 参数给。
public final class UDToggleView: UDTwoStateButton {
    /// 开态轨道色；nil 用当前强调色并跟随切换。AI 介入开关传 `NSColor(UD.aiAccent)`。
    public var tint: NSColor? { didSet { refresh() } }

    /// 旋钮位置，0 关 1 开；切换时由动画推进。
    @objc private dynamic var knobPosition: CGFloat = 0 { didSet { needsDisplay = true } }

    public init(isOn: Bool = false, tint: NSColor? = nil, accessibilityName: String? = nil,
                onChange: ((Bool) -> Void)? = nil) {
        self.tint = tint
        super.init(isOn: isOn, onChange: onChange)
        knobPosition = isOn ? 1 : 0
        setAccessibilityLabel(accessibilityName)
        setAccessibilitySubrole(.switch)
    }

    override var contentSize: CGSize { CGSize(width: 40, height: 24) }
    override var contentOpacity: CGFloat { isEnabled ? 1 : 0.45 }

    private var track: CGRect {
        CGRect(x: bounds.midX - 20, y: bounds.midY - 12, width: 40, height: 24)
    }

    override var shapePath: CGPath {
        CGPath(roundedRect: track, cornerWidth: 12, cornerHeight: 12, transform: nil)
    }

    public override class func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == #keyPath(knobPosition) ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }

    override func stateChanged() {
        super.stateChanged()
        let target: CGFloat = isOn ? 1 : 0
        NSAnimationContext.runAnimationGroup { context in
            // 不在屏上时直接到位；时长 0 也走 animator，能顶掉正在跑的那段。
            context.duration = window == nil ? 0 : 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().knobPosition = target
        }
    }

    override func drawContent() {
        // 关态灰与开态色按位置交叉淡入。
        UDNativeDrawing.withOpacity(1 - knobPosition) { UDNativeDrawing.fill(shapePath, NSColor(UD.uw10)) }
        UDNativeDrawing.withOpacity(knobPosition) { UDNativeDrawing.fill(shapePath, tint ?? NSColor(UD.accent)) }
        let progress = isRTL ? 1 - knobPosition : knobPosition
        UDNativeDrawing.knob(CGRect(x: track.minX + 2 + 16 * progress, y: track.minY + 2, width: 20, height: 20))
    }
}

/// `UDCheckbox` 的 AppKit 版：方形勾选框，可带文字（`title`）。文字放不下时折行，高度跟着变。
/// 没有「密集」变体：原生绘制没有 SwiftUI 那种逐个 `Button` 的开销。
public final class UDCheckboxView: UDTwoStateButton {
    /// 选中底色；nil 用当前强调色并跟随切换。
    public var tint: NSColor? { didSet { refresh() } }
    /// 选中时方块里的 SF 符号（主键列用 `key.fill`）。
    public var glyph: String { didSet { refresh() } }
    public var boxSize: CGFloat { didSet { if boxSize != oldValue { contentChanged() } } }
    /// 符号相对方块边长的大小；`key.fill` 这类实心符号要调小。
    public var glyphScale: CGFloat { didSet { refresh() } }

    public init(_ title: String = "", isOn: Bool = false, tint: NSColor? = nil, glyph: String = "checkmark",
                boxSize: CGFloat = 16, glyphScale: CGFloat = 0.62, onChange: ((Bool) -> Void)? = nil) {
        self.tint = tint
        self.glyph = glyph
        self.boxSize = boxSize
        self.glyphScale = glyphScale
        super.init(isOn: isOn, onChange: onChange)
        self.title = title
        allowTextCompression()
    }

    public override var title: String { didSet { if title != oldValue { contentChanged() } } }

    private static let spacing: CGFloat = 8
    private static let titleFont = UDNSFont.body

    /// 文字区实际分到的宽度；还没布局时为 nil，按一行算。
    private var titleWidth: CGFloat? {
        bounds.width > 0 ? max(bounds.width - boxSize - Self.spacing, 0) : nil
    }

    private var titleHeight: CGFloat {
        let oneLine = UDPanelNativeStyle.singleLineHeight(Self.titleFont)
        guard let titleWidth, titleWidth < UDPanelNativeStyle.textWidth(title, font: Self.titleFont) else { return oneLine }
        return UDPanelNativeStyle.wrappedTextHeight(title, font: Self.titleFont, width: titleWidth)
    }

    override var contentSize: CGSize {
        guard !title.isEmpty else { return CGSize(width: boxSize, height: boxSize) }
        return CGSize(width: boxSize + Self.spacing + UDPanelNativeStyle.textWidth(title, font: Self.titleFont),
                      height: max(boxSize, titleHeight))
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        // 折行数取决于宽度，分到新宽度后重报高度。
        if widthChanged, !title.isEmpty { invalidateIntrinsicContentSize() }
    }

    override var contentOpacity: CGFloat { isEnabled ? 1 : 0.45 }

    private var box: CGRect {
        CGRect(x: leadingX(0, width: boxSize), y: bounds.midY - boxSize / 2, width: boxSize, height: boxSize)
    }

    override var shapePath: CGPath { UDNativeDrawing.roundedPath(box, radius: boxSize * 0.3) }

    override func stateChanged() {
        super.stateChanged()
        guard window != nil else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.12
        layer?.add(fade, forKey: "udesignkit.check")
    }

    override func drawContent() {
        let fill = isOn ? tint ?? NSColor(UD.accent) : NSColor(showsHover ? UD.uw10 : UD.uw08)
        UDNativeDrawing.fill(shapePath, fill)
        if isOn {
            UDNativeDrawing.symbol(glyph, size: boxSize * glyphScale, weight: .bold, color: .white,
                                   center: CGPoint(x: box.midX, y: box.midY))
        }
        let width = titleWidth ?? 0
        let rect = CGRect(x: leadingX(boxSize + Self.spacing, width: width), y: bounds.midY - titleHeight / 2,
                          width: width, height: titleHeight)
        UDPanelNativeStyle.drawWrapped(title, font: Self.titleFont, color: NSColor(UD.text), rect: rect,
                                       alignment: isRTL ? .right : .left)
    }
}

/// `UDTriCheckbox` 的 AppKit 版：全选 / 部分 / 未选。
///
/// 按下只触发 `onPress`，不自己换状态：下一个态由调用方按授权 / 回收推算后写回 `triState`。
/// 禁用时不自动压暗，由调用方用 `alphaValue` 表达（锁定、只读等深浅不同）。
public final class UDTriCheckboxView: UDNativeButton {
    public var triState: UDTriState { didSet { if triState != oldValue { refresh() } } }
    public var side: CGFloat { didSet { if side != oldValue { contentChanged() } } }
    /// nil 用当前强调色并跟随切换。
    public var tint: NSColor? { didSet { refresh() } }

    public init(state: UDTriState = .off, side: CGFloat = 22, tint: NSColor? = nil, accessibilityName: String? = nil,
                onPress: (() -> Void)? = nil) {
        self.triState = state
        self.side = side
        self.tint = tint
        super.init()
        self.onPress = onPress
        setAccessibilityLabel(accessibilityName)
        setAccessibilityRole(.checkBox)
    }

    /// 系统复选框的约定：0 未选、1 选中、2 部分选中。
    public override func accessibilityValue() -> Any? {
        switch triState {
        case .off: 0
        case .on: 1
        case .part: 2
        }
    }

    override var contentSize: CGSize { CGSize(width: side, height: side) }

    private var box: CGRect {
        CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    }

    override var shapePath: CGPath { UDNativeDrawing.roundedPath(box, radius: side * 0.27) }

    override func drawContent() {
        let tint = tint ?? NSColor(UD.accent)
        let center = CGPoint(x: box.midX, y: box.midY)
        switch triState {
        case .off:
            UDNativeDrawing.fill(shapePath, NSColor(UD.uw05))
        case .on:
            UDNativeDrawing.fill(shapePath, tint)
            UDNativeDrawing.symbol("checkmark", size: side * 0.45, weight: .bold, color: .white, center: center)
        case .part:
            // 暗夜的「部分」和「全选」一样是实心底、白色记号（横杠对勾之分）。
            let solid = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            UDNativeDrawing.withOpacity(solid ? 1 : 0.22) { UDNativeDrawing.fill(shapePath, tint) }
            if !solid {
                let ring = UDNativeDrawing.roundedPath(box.insetBy(dx: 0.5, dy: 0.5), radius: side * 0.27)
                UDNativeDrawing.withOpacity(0.35) { UDNativeDrawing.stroke(ring, tint, width: 1) }
            }
            let bar = CGRect(x: center.x - side * 0.225, y: center.y - 0.9, width: side * 0.45, height: 1.8)
            UDNativeDrawing.fill(CGPath(roundedRect: bar, cornerWidth: 0.9, cornerHeight: 0.9, transform: nil),
                                 solid ? .white : tint)
        }
    }
}

/// `UDPillToggle` 的 AppKit 版：「点 + 标签 + 说明」的整条胶囊。
///
/// 按下只触发 `onPress`，不自己换 `isOn`，便于调用方先去授权 / 回收再写回结果。
public final class UDPillToggleView: UDNativeButton {
    public var isOn: Bool { didSet { if isOn != oldValue { refresh() } } }
    public var hint: String? {
        didSet {
            setAccessibilityHelp(hint)
            contentChanged()
        }
    }
    /// 开态状态点颜色；nil 用当前强调色并跟随切换。
    public var onDot: NSColor? { didSet { refresh() } }

    public init(_ title: String, hint: String? = nil, isOn: Bool = false, onDot: NSColor? = nil,
                onPress: (() -> Void)? = nil) {
        self.isOn = isOn
        self.hint = hint
        self.onDot = onDot
        super.init()
        self.title = title
        self.onPress = onPress
        setAccessibilityRole(.checkBox)
        setAccessibilityHelp(hint)
        allowTextCompression()
    }

    public override var title: String { didSet { if title != oldValue { contentChanged() } } }

    public override func accessibilityValue() -> Any? { isOn ? 1 : 0 }

    private static let labelFont = UDNSFont.mono(11.5, weight: .semibold)
    private static let hintFont = UDNSFont.font(11)
    private static let spacing: CGFloat = 7
    private static let padding = CGSize(width: 13, height: 8)
    private static let dot: CGFloat = 6

    override var contentSize: CGSize {
        var width = Self.padding.width * 2 + Self.dot + Self.spacing + UDPanelNativeStyle.textWidth(title, font: Self.labelFont)
        var height = UDPanelNativeStyle.singleLineHeight(Self.labelFont)
        if let hint {
            width += Self.spacing + UDPanelNativeStyle.textWidth(hint, font: Self.hintFont)
            height = max(height, UDPanelNativeStyle.singleLineHeight(Self.hintFont))
        }
        return CGSize(width: width, height: height + Self.padding.height * 2)
    }

    override var contentOpacity: CGFloat { isEnabled ? 1 : 0.6 }
    override var shapePath: CGPath { UDNativeDrawing.roundedPath(bounds, radius: 9) }

    override func drawContent() {
        let fill = isOn ? UD.accentTint : (showsHover ? UD.panelHover : UD.bg)
        UDNativeDrawing.fill(shapePath, NSColor(fill))
        if !isOn {
            let edge = UDNativeDrawing.roundedPath(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 8.5)
            UDNativeDrawing.stroke(edge, NSColor(UD.border), width: 1)
        }

        let midY = bounds.midY
        var x = Self.padding.width
        let dot = CGRect(x: leadingX(x, width: Self.dot), y: midY - Self.dot / 2, width: Self.dot, height: Self.dot)
        UDNativeDrawing.fill(CGPath(ellipseIn: dot, transform: nil),
                             isOn ? onDot ?? NSColor(UD.accentInk) : NSColor(UD.uw10))
        x += Self.dot + Self.spacing

        for (text, font, color) in [(title, Self.labelFont, isOn ? UD.text : UD.text2), (hint ?? "", Self.hintFont, UD.text2)] {
            let width = min(UDPanelNativeStyle.textWidth(text, font: font), max(bounds.width - Self.padding.width - x, 0))
            UDPanelNativeStyle.drawSingleLine(text, font: font, color: NSColor(color), x: leadingX(x, width: width),
                                              width: width, centerY: midY)
            x += width + Self.spacing
        }
    }
}
#endif
