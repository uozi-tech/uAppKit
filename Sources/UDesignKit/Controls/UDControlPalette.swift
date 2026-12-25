import SwiftUI

// 自绘控件的风格枚举与配色：SwiftUI 版（`UDButton` …）和 AppKit 版（`UDButtonView` …）共用这一份。
// 两版并存期间改配色只改这里，不要在任何一版里另写一套。

/// 一个控件在某个视觉态下的底色与前景色。v2「填充即边界」：没有描边色。
struct UDControlPalette {
    var background: Color
    var foreground: Color
}

/// 文字按钮的风格。SwiftUI 侧写作 `UDButton.Style`。
public enum UDButtonKind: Sendable {
    case primary, secondary, ghost, danger, link

    /// 进行中转子的颜色：按钮的基准文本色。
    @MainActor var spinnerTint: Color {
        switch self {
        case .primary: UD.actionInk
        case .link: UD.accentInk
        case .secondary, .ghost: UD.text2
        case .danger: UD.danger
        }
    }

    /// 优先级：禁用 → 按下 → 悬停 → 默认。
    @MainActor func palette(enabled: Bool, hovering: Bool, pressed: Bool) -> UDControlPalette {
        let active = hovering || pressed
        switch self {
        case .primary:
            guard enabled else {
                return UDControlPalette(background: UD.actionFillDisabled, foreground: UD.actionInk.opacity(0.45))
            }
            let fill = pressed ? UD.actionFillPressed : (hovering ? UD.actionFillHover : UD.actionFill)
            return UDControlPalette(background: fill, foreground: UD.actionInk)

        case .secondary, .ghost:
            // 次按钮 / 幽灵：调色板 button2 三态填充、无边。
            guard enabled else { return UDControlPalette(background: UD.uw03, foreground: UD.text4) }
            let fill = pressed ? UD.button2Pressed : (hovering ? UD.button2Hover : UD.button2)
            return UDControlPalette(background: fill, foreground: active ? UD.text : UD.text2)

        case .danger:
            guard enabled else {
                return UDControlPalette(background: UD.danger.opacity(0.07), foreground: UD.danger.opacity(0.45))
            }
            return UDControlPalette(background: UD.danger.opacity(active ? 0.22 : 0.14),
                                    foreground: active ? UD.dangerHover : UD.danger)

        case .link:
            // 透明文字链：无底无边，accent 文字；禁用 text4，按下略降透明。
            guard enabled else { return UDControlPalette(background: .clear, foreground: UD.text4) }
            return UDControlPalette(background: .clear, foreground: pressed ? UD.accentInk.opacity(0.7) : UD.accentInk)
        }
    }
}

/// 图标钮的风格。SwiftUI 侧写作 `UDIconButton.Style`。
public enum UDIconButtonKind: Sendable {
    case plain, filled, bordered, danger

    /// 提成常量而非现调 `UD.dyn`——理由见 `UD.dyn` 的注释。
    private static let plainPressed = UD.dyn(.white(0.12), .black(0.10))

    static func glyphPointSize(size: CGFloat) -> CGFloat { size <= 20 ? 10 : 12 }
    static func cornerRadius(size: CGFloat) -> CGFloat { size >= 30 ? UD.Radius.md : UD.Radius.sm }

    @MainActor func palette(enabled: Bool, hovering: Bool, pressed: Bool) -> UDControlPalette {
        let active = hovering || pressed
        switch self {
        case .plain:
            guard enabled else { return UDControlPalette(background: .clear, foreground: UD.text4) }
            let fill = pressed ? Self.plainPressed : (hovering ? UD.panelHover : .clear)
            return UDControlPalette(background: fill, foreground: active ? UD.text : UD.text3)
        case .filled:
            return UDButtonKind.primary.palette(enabled: enabled, hovering: hovering, pressed: pressed)
        case .bordered:
            guard enabled else { return UDControlPalette(background: UD.button2, foreground: UD.text4) }
            return UDButtonKind.secondary.palette(enabled: true, hovering: hovering, pressed: pressed)
        case .danger:
            guard enabled else { return UDControlPalette(background: .clear, foreground: UD.text4) }
            return UDControlPalette(background: active ? UD.danger.opacity(0.14) : .clear,
                                    foreground: active ? UD.danger : UD.text3)
        }
    }
}

/// 分段控件的段底色。
enum UDSegmentedPalette {
    /// 未选中段的悬停底。
    static let hover = UD.dyn(.white(0.05), .black(0.05))
    /// 选中段的底：日间白色浮起、暗夜提亮一档，都不带色相。
    static let selected = UD.dyn(.white(0.13), .white(1.0))
}

/// 输入框三件（单行 / 搜索 / 多行）的底、描边和焦点环。优先级：错误 > 聚焦 > 闲置。
enum UDInputPalette {
    private static let disabled = UD.dyn(.white(0.02), .black(0.025))

    /// 暗：白 6% 填充承担边界；日：白底 + `inputBorder` 细边。
    static func background(enabled: Bool) -> Color { enabled ? UD.inputFill : disabled }

    /// 闲置时日间是细边、暗夜透明（占位防跳动）。
    @MainActor static func border(focused: Bool, hasError: Bool) -> Color {
        hasError ? UD.danger : (focused ? UD.accentLine : UD.inputBorder)
    }

    /// 外面那圈 3pt 柔环：强调色 13% / 错误 12%。
    @MainActor static func ring(focused: Bool, hasError: Bool, shown: Bool) -> Color {
        guard shown else { return .clear }
        return hasError ? UD.danger.opacity(0.12) : (focused ? UD.accentInk.opacity(0.13) : .clear)
    }
}
