import SwiftUI
import Observation

/// 5 个可选强调色。每色提供 accent / hover / ink / soft / pressed 五槽位的深/浅 `UD.ColorSpec`。
/// `.blue` 取组件库调色板的主色三态（Ant Design 预设：深 #1668DC / #3C89E8 / #65A9F3，
/// 浅 #1677FF / #4096FF / #69B1FF）；其余从 base 派生。纯值类型，可单测。
/// hover / pressed 一律**向亮色**走（pressed 最亮），与调色板「base · hover · pressed 逐级变亮」一致。
///
/// **暗夜下的蓝分两档**：主蓝 #1668DC 放在深底上只有 3.3:1，当文字太暗。
/// - 文字、图标（`inkSpec`）用亮一档的蓝 #85B8FF，各层底上 ≥6:1；描边（`lineSpec`）用 #3C89E8；
/// - 选中 / 强调的淡底仍是主蓝，按深底加大不透明度，上面的亮蓝字 ≥4.5:1；
/// - 主操作按钮、开关、勾选框用实心主蓝，上面的文字图标一律白色。
/// 2026-12-21 曾把文字和淡底都换成中性白，结果选了蓝色的界面几乎看不出强调色，12-22 改成现在这样。
/// 实心蓝上要压白字，所以这一档的 hover 只提亮到白字仍 ≥4.5:1，按下则加深。
public enum AccentColor: String, CaseIterable, Identifiable, Sendable {
    case blue, purple, green, orange, red
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .blue:   return String(localized: "蓝", bundle: ModuleBundle.bundle, comment: "强调色名")
        case .purple: return String(localized: "紫", bundle: ModuleBundle.bundle, comment: "强调色名")
        case .green:  return String(localized: "绿", bundle: ModuleBundle.bundle, comment: "强调色名")
        case .orange: return String(localized: "橙", bundle: ModuleBundle.bundle, comment: "强调色名")
        case .red:    return String(localized: "红", bundle: ModuleBundle.bundle, comment: "强调色名")
        }
    }

    public func base(dark: Bool) -> UD.ColorSpec {
        switch self {
        case .blue:   return dark ? .hex(0x1668DC) : .hex(0x1677FF)
        case .purple: return dark ? .hex(0xBF5AF2) : .hex(0xAF52DE)
        case .green:  return dark ? .hex(0x30D158) : .hex(0x34C759)
        case .orange: return dark ? .hex(0xFF9F0A) : .hex(0xFF8A00)
        case .red:    return dark ? .hex(0xFF5A5A) : .hex(0xFF3B30)
        }
    }

    public func accentSpec(dark: Bool) -> UD.ColorSpec { base(dark: dark) }

    /// 暗夜下主色太暗、不能直接当文字和描边，主操作按钮用实心底（见类型说明）。只有蓝色。
    var isDeepInDark: Bool { self == .blue }

    /// 悬停色：调色板 hover（Ant 5 号色）。非蓝色向白混 18%，与蓝色两档的提亮幅度相当。
    /// 暗夜的蓝只用在实心底上：#2472E0，白字 4.6:1。
    public func hoverSpec(dark: Bool) -> UD.ColorSpec {
        if self == .blue { return dark ? .hex(0x2472E0) : .hex(0x4096FF) }
        return base(dark: dark).mixedWithWhite(0.18)
    }

    /// 文字 / 图标用的强调色。日间即主色（调色板 accentInk = primary）；暗夜深底上主色偏暗，
    /// 文字再提亮一档。暗夜的蓝另取 #85B8FF：同色相，按比例提亮到不了这么亮。
    public func inkSpec(dark: Bool) -> UD.ColorSpec {
        if self == .blue { return dark ? .hex(0x85B8FF) : base(dark: false) }
        return base(dark: dark).brightened(dark ? 1.22 : 0.84)
    }

    /// 状态描边。暗夜的蓝提亮到 #3C89E8，在各层底上 ≥3:1。
    func lineSpec(dark: Bool) -> UD.ColorSpec {
        dark && isDeepInDark ? .hex(0x3C89E8) : base(dark: dark)
    }

    /// 强调淡底。暗夜的蓝本身就深，10% 叠上去看不出，用 24%。
    public func softSpec(dark: Bool) -> UD.ColorSpec {
        if dark, isDeepInDark { return base(dark: true).withAlpha(0.24) }
        return base(dark: dark).withAlpha(dark ? 0.10 : 0.12)
    }

    /// 按下色：调色板 pressed（Ant 4 号色，比 hover 更亮）。非蓝色向白混 36%。
    /// 暗夜的蓝上面压着白字，再亮就看不清了，改成加深：#1259C0，白字 6.5:1。
    public func pressedSpec(dark: Bool) -> UD.ColorSpec {
        if self == .blue { return dark ? .hex(0x1259C0) : .hex(0x69B1FF) }
        return base(dark: dark).mixedWithWhite(0.36)
    }
}

public extension UD.ColorSpec {
    /// 同色相、换 alpha。
    nonisolated func withAlpha(_ alpha: CGFloat) -> UD.ColorSpec { UD.ColorSpec(r: r, g: g, b: b, a: alpha) }
    /// 各分量乘 factor 并 clamp 到 0...1（factor>1 提亮 / <1 加深）。
    nonisolated func brightened(_ factor: CGFloat) -> UD.ColorSpec {
        func c(_ x: CGFloat) -> CGFloat { min(max(x * factor, 0), 1) }
        return UD.ColorSpec(r: c(r), g: c(g), b: c(b), a: a)
    }
    /// 向白色混合 t（0=原色，1=纯白）。
    nonisolated func mixedWithWhite(_ t: CGFloat) -> UD.ColorSpec {
        func mix(_ x: CGFloat) -> CGFloat { x * (1 - t) + t }
        return UD.ColorSpec(r: mix(r), g: mix(g), b: mix(b), a: a)
    }
    /// 向中性灰(0.5)收敛 t（0=原色，1=全灰）。
    nonisolated func desaturated(_ t: CGFloat) -> UD.ColorSpec {
        func mix(_ x: CGFloat) -> CGFloat { x * (1 - t) + 0.5 * t }
        return UD.ColorSpec(r: mix(r), g: mix(g), b: mix(b), a: a)
    }
}

/// 强调色的运行时真源。`@Observable` —— `UD.accent*` getter 同步读 `selected`，
/// SwiftUI body 求值期的访问被 Observation 追踪，故切色全局自动重渲染。
@MainActor @Observable public final class AccentState {
    public static let shared = AccentState()
    public static let key = "accentColor"

    @ObservationIgnored private let defaults: UserDefaults

    @ObservationIgnored private nonisolated(unsafe) var defaultsObserver: NSObjectProtocol?

    public var selected: AccentColor {
        didSet {
            guard defaults.string(forKey: AccentState.key) != selected.rawValue else { return }
            defaults.set(selected.rawValue, forKey: AccentState.key)
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.selected = defaults.string(forKey: AccentState.key).flatMap(AccentColor.init) ?? .blue
        // 偏好同步在本进程内直接写 UserDefaults。不跟着变的话，新颜色要等下次启动才显现，
        // 用户看到的就是「更新完 App 颜色自己变了」。
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.followStoredValue() }
        }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    /// 读不懂的值（键被删、新版本同步来的新颜色）不跟：退回蓝色会经 `didSet` 把它写坏。
    private func followStoredValue() {
        guard let raw = defaults.string(forKey: AccentState.key),
              let stored = AccentColor(rawValue: raw),
              stored != selected else { return }
        selected = stored
    }
}

// Note: uTerm's `commandPaletteAccentItems()` (⌘K palette integration) was
// intentionally dropped in the uTable port — uTable has no command palette.
// Accent selection is driven directly through `AccentState.shared.selected`.
