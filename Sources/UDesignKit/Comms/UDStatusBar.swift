import SwiftUI

/// uTerm DesignKit 遥测页脚条 —— 窗口底部状态栏（设计稿 `Components.html` StatusBar）。
///
/// 纯展示组件：只读 `UD` token + 普通值输入，不依赖任何 domain model。
/// 单行等宽，左侧平台 / endpoint，右侧 uptime / load / cpu / mem / disk / time。

// MARK: - 单条遥测项

/// 状态栏 / 行内单条遥测项：图标 + 标签，整体按 `color` 着色。
///
/// `id` 由 `key`（缺省取 `systemImage`）确定性派生：标签每秒在变（时间、负载），身份不能跟着变，
/// 否则状态栏每次刷新都把所有项当新视图重建。同图标的多项由 `UDStatusBar` 按出现次序区分。
public struct UDFooterItem: View, Identifiable {
    public let id: UUID
    let systemImage: String
    let color: Color
    let label: String
    var iconSize: CGFloat = 11

    /// - Parameter key: 项身份的键；nil 时用 `systemImage`。
    public init(systemImage: String, color: Color, label: String, iconSize: CGFloat = 11, key: String? = nil) {
        self.id = UDStableID.uuid("ud.footer:" + (key ?? systemImage))
        self.systemImage = systemImage
        self.color = color
        self.label = label
        self.iconSize = iconSize
    }

    public var body: some View {
        HStack(spacing: UD.Space.xxs) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize))
                .opacity(0.9)
            Text(label)
        }
        .font(UD.monoKbd)
        .foregroundStyle(color)
        .lineLimit(1)
    }
}

// MARK: - 状态栏

/// 遥测页脚条：高 22、横向内边距 8、项间距 10、面板底 + 顶部 1px 描边。
public struct UDStatusBar: View {
    let leading: [UDFooterItem]
    let trailing: [UDFooterItem]

    /// 只有前导组。
    public init(items: [UDFooterItem]) {
        self.leading = items
        self.trailing = []
    }

    /// `nil` / 不传 → 设计稿示例数据。产品界面里忘了传数据会静悄悄显示一台假服务器，所以不再默认。
    @available(*, deprecated, message: "不再默认填示例数据：传 items，或 UDStatusBar(leading: UDStatusBar.sampleLeading, trailing: UDStatusBar.sampleTrailing)")
    public init(items: [UDFooterItem]? = nil) {
        if let items {
            self.init(items: items)
        } else {
            self.init(leading: UDStatusBar.sampleLeading, trailing: UDStatusBar.sampleTrailing)
        }
    }

    /// 自定义分组（前导组 + 尾随组）。
    public init(leading: [UDFooterItem], trailing: [UDFooterItem]) {
        self.leading = leading
        self.trailing = trailing
    }

    public var body: some View {
        HStack(spacing: UD.Space.md) {
            ForEach(UDStableID.keyed(leading, id: \.id), id: \.key) { $0.item }
            Spacer(minLength: UD.Space.md)
            ForEach(UDStableID.keyed(trailing, id: \.id), id: \.key) { $0.item }
        }
        .font(UD.monoKbd)
        .lineLimit(1)
        .padding(.horizontal, UD.Space.sm)
        .frame(height: 22)
        .background(UD.panel)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(UD.border)
                .frame(height: 1)
        }
    }

    // MARK: 设计稿示例（预览 / Gallery 用）

    public static let sampleLeading: [UDFooterItem] = [
        UDFooterItem(systemImage: "shippingbox", color: UD.mPlatform, label: "Ubuntu 22.04 LTS"),
        UDFooterItem(systemImage: "server.rack", color: UD.mEndpoint, label: "root@203.0.113.10:22"),
    ]

    public static let sampleTrailing: [UDFooterItem] = [
        UDFooterItem(systemImage: "clock", color: UD.mUptime, label: "47d 16h"),
        UDFooterItem(systemImage: "waveform.path.ecg", color: UD.mLoad, label: "0.42"),
        UDFooterItem(systemImage: "cpu", color: UD.mCPU, label: "8x 2.40GHz"),
        UDFooterItem(systemImage: "chart.bar", color: UD.mMem, label: "1.2 GB · 30.0%"),
        UDFooterItem(systemImage: "cylinder.split.1x2", color: UD.mDisk, label: "42.1 GB · 21.0%"),
        UDFooterItem(systemImage: "calendar", color: UD.mEndpoint, label: "14:22:08"),
    ]
}

// MARK: - 版权页脚

/// 居中版权行（设计稿 about / 设置底部）。
public struct UDCopyrightFooter: View {
    public init() {}

    public var body: some View {
        // 版权行原样显示，不进文案目录（不带 bundle 的字面量会去 app 的主 bundle 查表）。
        Text(verbatim: "© 2024–2026 uozi · All rights reserved")
            .font(UD.font(13))
            .foregroundStyle(UD.text4)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
    }
}

#Preview {
    VStack(spacing: UD.Space.xxxl) {
        UDStatusBar(leading: UDStatusBar.sampleLeading, trailing: UDStatusBar.sampleTrailing)
            .frame(width: 760)
            .clipShape(RoundedRectangle(cornerRadius: UD.Radius.md, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: UD.Radius.md, style: .continuous)
                    .strokeBorder(UD.border, lineWidth: 1)
            }

        HStack(spacing: UD.Space.md) {
            UDFooterItem(systemImage: "cpu", color: UD.mCPU, label: "8x 2.40GHz")
            UDFooterItem(systemImage: "chart.bar", color: UD.mMem, label: "1.2 GB · 30.0%")
            UDFooterItem(systemImage: "clock", color: UD.mUptime, label: "47d 16h")
        }

        UDCopyrightFooter()
            .frame(width: 760)
    }
    .padding(UD.Space.xxxl)
    .background(UD.bg)
}
