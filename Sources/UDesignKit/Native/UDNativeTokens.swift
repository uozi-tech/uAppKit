#if canImport(AppKit)
import AppKit
import SwiftUI

/// `UD` 颜色 token 的 `NSColor` 版，给不 `import SwiftUI` 的界面代码用。
/// 值都从 `UD` 取，深浅外观照旧在绘制时解析；写进 `CALayer` 的 `cgColor` 要在外观变化时重设。
@MainActor
public enum UDNSColor {
    // 表面
    public static let bg = NSColor(UD.bg)
    public static let panel = NSColor(UD.panel)
    public static let panelHi = NSColor(UD.panelHi)
    public static let panelHover = NSColor(UD.panelHover)
    public static let pageBg = NSColor(UD.pageBg)
    public static let card = NSColor(UD.card)
    public static let overlay = NSColor(UD.overlay)
    public static let overlayHi = NSColor(UD.overlayHi)
    // 描边与文字
    public static let border = NSColor(UD.border)
    public static let borderHi = NSColor(UD.borderHi)
    public static let text = NSColor(UD.text)
    public static let text2 = NSColor(UD.text2)
    public static let text3 = NSColor(UD.text3)
    public static let text4 = NSColor(UD.text4)
    // 语义状态
    public static let success = NSColor(UD.success)
    public static let warning = NSColor(UD.warning)
    public static let caution = NSColor(UD.caution)
    public static let danger = NSColor(UD.danger)
    public static let info = NSColor(UD.info)
    // 填充
    public static let rowHover = NSColor(UD.rowHover)
    public static let uw04 = NSColor(UD.uw04)
    public static let uw05 = NSColor(UD.uw05)
    public static let uw08 = NSColor(UD.uw08)
    public static let uw10 = NSColor(UD.uw10)

    // 强调色：每次读都是当前选中的那一套。拿它配置了视图之后要自己跟随切换，
    // 把读取放进 `UDObservation` 即可；本包的控件已经会自己重绘。
    public static var accent: NSColor { NSColor(UD.accent) }
    public static var accentInk: NSColor { NSColor(UD.accentInk) }
    public static var accentTint: NSColor { NSColor(UD.accentTint) }
    public static var accentLine: NSColor { NSColor(UD.accentLine) }
    public static var rowSelected: NSColor { NSColor(UD.rowSelected) }
}

/// `UD` 字阶的 `NSFont` 版。
public enum UDNSFont {
    public static func font(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    public static func mono(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    public static var title: NSFont { font(28, weight: .semibold) }
    public static var h2: NSFont { font(16, weight: .medium) }
    public static var body: NSFont { font(13) }
    public static var control: NSFont { font(12.5, weight: .medium) }
    public static var caption: NSFont { font(11) }
}
#endif
