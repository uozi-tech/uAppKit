import SwiftUI
import UDesignKit

// 「现在」一侧的字号、行距、间距照抄各 app 源码（main）；「提案」一侧文案不变；密集页另外去掉了表格外框和胶囊底，过淡的说明文字从 text4 提到 text3。

// MARK: - 设置页（uTerm，现在 = UDesignKit 真组件）

struct SettingItem { var label: String; var hint: String?; var on: Bool }

private let settingGroups: [(String, [SettingItem])] = [
    ("安全", [
        .init(label: "应用锁", hint: "启动 uTerm 时要求触控 ID 或登录密码。", on: true),
        .init(label: "未知主机密钥时询问", hint: "删除主机指纹后，下次连接需重新确认。", on: true),
        .init(label: "允许已配对的设备开通主人的其它设备", hint: nil, on: false),
    ]),
    ("后台服务", [
        .init(label: "后台运行", hint: "后台实例不弹窗口，也不显示 Dock 图标。合盖仍会睡眠。要合盖使用，请接上电源和外接显示器。", on: true),
        .init(label: "命令行接口", hint: "密码与私钥不交给命令行工具。允许执行命令等同于授予对主机的完全访问。", on: false),
    ]),
]

struct SettingsBefore: View {
    var body: some View {
        VStack(alignment: .leading, spacing: UDSettingsMetrics.groupSpacing) {
            UDSettingsPageHeader(title: "通用", subtitle: "光标、回滚缓冲与退出时的行为")
            ForEach(settingGroups, id: \.0) { group in
                UDSettingsGroup(title: group.0) {
                    ForEach(group.1, id: \.label) { item in
                        UDSettingsRow(label: item.label, hint: item.hint) { UDToggle(.constant(item.on)) }
                    }
                }
            }
        }
    }
}

struct SettingsAfter: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 4) {
                Text("通用").style(.page)
                Text("光标、回滚缓冲与退出时的行为").style(.note, UD.text3)
            }
            .padding(.horizontal, 2)
            ForEach(settingGroups, id: \.0) { group in
                VStack(alignment: .leading, spacing: 8) {
                    Text(group.0).style(.strong).padding(.horizontal, 2)
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(group.1, id: \.label) { item in
                            HStack(alignment: .center, spacing: 0) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.label).style(.body)
                                    if let hint = item.hint { Text(hint).style(.note, UD.text3) }
                                }
                                Spacer(minLength: 28)
                                UDToggle(.constant(item.on)).layoutPriority(1)
                            }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 14)
                    .udSettingsCard()
                }
            }
        }
    }
}

// MARK: - 长文（uGit 的 PR 正文，MarkdownMetrics / MarkdownTextStyle）

private let prIntro: [(String, Bool)] = [
    ("推送失败后，", false), ("RetryQueue", true),
    (" 会按 1、2、4 秒的间隔重试。之前每次重试都重新读取钥匙串，锁屏时会弹出授权框，用户回来看到的是一排重复的提示。现在令牌只在队列开始时读取一次，锁屏期间暂停，解锁后继续。", false),
]
private let prItems: [[(String, Bool)]] = [
    [("网络错误重试 3 次，鉴权错误不重试", false)],
    [("超过 128 MB 的 LFS 对象单独排队，不阻塞普通提交", false)],
    [("日志里的远端地址去掉了用户名和 ", false), ("token", true)],
]
private let prTest: [(String, Bool)] = [
    ("在 GitHub 和 Gitea 上各推送了一次大仓库，中途断网再恢复，提交没有丢，也没有重复推送。", false),
]

struct ReadingBefore: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("推送失败后的重试").old(15, .semibold)
            Text(rich(prIntro, code: 12)).old(13, spacing: 3)
            Text("改动").old(14, .semibold).padding(.top, 6)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(prItems.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").old(13, .regular, UD.text3).frame(width: 14)
                        Text(rich(prItems[i], code: 12)).old(13, spacing: 3)
                    }
                }
            }
            Text("测试").old(14, .semibold).padding(.top, 6)
            Text(rich(prTest, code: 12)).old(13, spacing: 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ReadingAfter: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("推送失败后的重试").style(.section).padding(.bottom, 6)
            Text(rich(prIntro, code: 13)).style(.reading)
            Text("改动").style(Style(size: 14, line: 20, weight: .semibold)).padding(.top, 24).padding(.bottom, 6)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(prItems.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").style(.reading, UD.text3).frame(width: 14)
                        Text(rich(prItems[i], code: 13)).style(.reading)
                    }
                }
            }
            Text("测试").style(Style(size: 14, line: 20, weight: .semibold)).padding(.top, 24).padding(.bottom, 6)
            Text(rich(prTest, code: 13)).style(.reading)
        }
        .frame(maxWidth: 14 * 40, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 密集页（uTable 权限页节选，字号照 UTablePermissionsScreen）

private let grants: [(String, String, [Bool])] = [
    ("orders", "订单主表", [true, true, true, false]),
    ("order_items", "订单明细", [true, true, false, false]),
    ("refund_requests", "退款申请", [true, false, false, false]),
]
private let verbs = ["SELECT", "INSERT", "UPDATE", "DELETE"]

struct DenseBefore: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Text("A").font(UD.mono(17, weight: .semibold)).frame(width: 44, height: 44)
                    .background(UD.uw06, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 9) {
                        Text("app_writer").font(UD.mono(20, weight: .semibold)).kerning(-0.2)
                        Text("可登录").old(10, .semibold, UD.text2).padding(.horizontal, 8).padding(.vertical, 2).background(UD.uw06, in: Capsule())
                    }
                    Text("应用写入账号，继承 2 个角色的权限。").old(12.5, .regular, UD.text3)
                }
            }
            HStack(spacing: 8) {
                Text("对象权限").old(13, .semibold)
                Text("public · 3 张表").old(10, .regular, UD.text4, mono: true)
            }
            .padding(.top, 26).padding(.bottom, 12)
            VStack(spacing: 0) {
                row("对象", nil, header: true) { i in Text(verbs[i]).old(10, .semibold, UD.text3, mono: true) }.padding(.vertical, 9)
                ForEach(grants, id: \.0) { g in
                    Rectangle().fill(UD.border).frame(height: 1)
                    row(g.0, g.1, header: false) { i in mark(g.2[i]) }.padding(.vertical, 8)
                }
            }
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(UD.border) }
            Text("列级授权仅支持 SELECT / INSERT / UPDATE；RLS 与策略请用 SQL 管理。").old(10.5, .regular, UD.text4).padding(.top, 8)
            HStack(spacing: 8) { Text("对象属主").old(13, .semibold); Text("2 个需处理").old(10, .regular, UD.text4, mono: true) }
                .padding(.top, 26).padding(.bottom, 12)
            VStack(alignment: .leading, spacing: 10) {
                Text("2 个对象的属主不是 shop_owner").old(11.5, .regular, UD.text2)
                Text("属主绕过授权检查，也决定谁能 ALTER / DROP。属主与库属主不一致时，迁移脚本可能因权限不足中断。").old(10.5, .regular, UD.text3)
            }
        }
    }

    private func row<C: View>(_ name: String, _ note: String?, header: Bool, @ViewBuilder cell: @escaping (Int) -> C) -> some View {
        HStack(spacing: 0) {
            if header { Text(name).old(11, .semibold, UD.text3) } else {
                HStack(spacing: 7) { Text(name).old(12, mono: true); if let note { Text(note).old(10.5, .regular, UD.text4) } }
            }
            Spacer(minLength: 8)
            ForEach(0..<4, id: \.self) { i in cell(i).frame(width: 58) }
        }
        .padding(.leading, 14).padding(.trailing, 6)
    }
}

@MainActor private func mark(_ on: Bool) -> some View {
    Image(systemName: on ? "checkmark" : "minus").font(.system(size: 10, weight: .semibold)).foregroundStyle(on ? UD.accentInk : UD.text4)
}

struct DenseAfter: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Text("A").font(UD.mono(15, weight: .semibold)).frame(width: 44, height: 44)
                    .background(UD.uw06, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text("app_writer").font(UD.mono(20, weight: .semibold))
                        Text("可登录").style(.label, UD.text3)
                    }
                    Text("应用写入账号，继承 2 个角色的权限。").style(.note, UD.text3)
                }
            }
            heading("对象权限", "public · 3 张表")
            VStack(spacing: 0) {
                row("对象", nil, header: true) { i in Text(verbs[i]).style(.metric, UD.text3) }.padding(.bottom, 6)
                ForEach(grants, id: \.0) { g in
                    row(g.0, g.1, header: false) { i in mark(g.2[i]) }.padding(.vertical, 7)
                }
            }
            Text("列级授权仅支持 SELECT / INSERT / UPDATE；RLS 与策略请用 SQL 管理。").style(.note, UD.text3).padding(.top, 8)
            heading("对象属主", "2 个需处理")
            VStack(alignment: .leading, spacing: 4) {
                Text("2 个对象的属主不是 shop_owner").style(.body)
                Text("属主绕过授权检查，也决定谁能 ALTER / DROP。属主与库属主不一致时，迁移脚本可能因权限不足中断。").style(.note, UD.text3)
            }
        }
    }

    private func heading(_ s: String, _ note: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) { Text(s).style(.section); Text(note).style(.label, UD.text3) }
            .padding(.top, 32).padding(.bottom, 8)
    }

    private func row<C: View>(_ name: String, _ note: String?, header: Bool, @ViewBuilder cell: @escaping (Int) -> C) -> some View {
        HStack(spacing: 0) {
            if header { Text(name).style(.label, UD.text3) } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) { Text(name).style(.code); if let note { Text(note).style(.label, UD.text3) } }
            }
            Spacer(minLength: 8)
            ForEach(0..<4, id: \.self) { i in cell(i).frame(width: 58) }
        }
    }
}

// MARK: - AI 面板（UDAgentIncrementalMarkdown / UDAgentToolTrace）

private let answer1: [(String, Bool)] = [
    ("502 集中在每天 03:00，正好是上游重启的时间。", false), ("keepalive_timeout", true),
    (" 设成了 65 秒，nginx 会继续用已经断开的连接，所以第一个请求失败。", false),
]
private let answer2: [(String, Bool)] = [
    ("把上游的空闲超时调到 75 秒以上，再打开 ", false), ("proxy_next_upstream", true), (" 就不会再报错。需要我改配置吗？", false),
]
private let tools = [("read_file", "/etc/nginx/nginx.conf"), ("run", "grep 502 access.log | tail -20")]

struct AgentBefore: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            bubble { Text("为什么 nginx 偶尔会 502？").old(12.5, spacing: 3) }
            ForEach(tools, id: \.0) { t in
                HStack(spacing: 6) { Text(t.0).old(11, mono: true); Text(t.1).old(10.5, .regular, UD.text3, mono: true) }
            }
            Text(rich(answer1, code: 12.5)).old(12.5, spacing: 3)
            Text(rich(answer2, code: 12.5)).old(12.5, spacing: 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AgentAfter: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            bubble { Text("为什么 nginx 偶尔会 502？").style(.reading) }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(tools, id: \.0) { t in
                    HStack(spacing: 6) { Text(t.0).style(.metric, UD.text2); Text(t.1).style(.metric, UD.text3) }
                }
            }
            .padding(.top, 20).padding(.bottom, 12)
            Text(rich(answer1, code: 13)).style(.reading)
            Text(rich(answer2, code: 13)).style(.reading).padding(.top, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor private func bubble<C: View>(@ViewBuilder _ content: () -> C) -> some View {
    content().padding(12).background(UD.accentTint, in: RoundedRectangle(cornerRadius: 10))
}
