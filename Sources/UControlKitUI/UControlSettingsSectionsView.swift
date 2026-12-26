// macOS 专用：整份文件用平台条件包住，理由同 `UAppKitBridge`。
#if os(macOS)

import AppKit
import SwiftUI
import UControlKit
import UDesignKit

/// `UControlSettingsSections` 的 AppKit 版：命令行接口 / 后台服务 / AI 技能三个分组，放进 `UDSettingsPageView` 的 `sections`。
///
/// 进窗口时刷新登录项状态、加载技能状态；app 回到前台时再刷新登录项（用户可能刚在系统设置里批准 / 关掉了它）。
@available(macOS 15.0, *)
public final class UControlSettingsSectionsView: NSView {
    /// `~/.local/bin/<ctl>` 开关的持久化值，由 app 存取。
    public struct ClientLinkPreference {
        public var isEnabled: () -> Bool
        public var setEnabled: (Bool) -> Void

        public init(isEnabled: @escaping () -> Bool, setEnabled: @escaping (Bool) -> Void) {
            self.isEnabled = isEnabled
            self.setEnabled = setEnabled
        }
    }

    private let copy: CLISettingsCopy
    private let control: ControlGateSettings
    private let socketPath: String
    private let background: BackgroundServiceSettings
    private let skills: SkillManagerModel
    private let clientLink: ClientLinkPreference?

    private let enabled = UDToggleView(), mutations = UDToggleView()
    private let copyButton: UDButtonView
    private let launchAtLogin = UDToggleView(), onDemand = UDToggleView()
    private var interfaceGroup: UDSettingsGroupView?
    private var backgroundGroup: UDSettingsGroupView?
    private var skillsGroup: UDSettingsGroupView?
    /// 行里的文字跟着状态变，状态没变就不重建，免得按钮按到一半被换掉。
    private var shown: [String: [String]] = [:]
    private var copiedReset: Task<Void, Never>?
    private var activation: NSObjectProtocol?
    private var observation: UDObservation?

    /// - Parameter clientLink: nil，或 `skills.clientLink` / `copy.clientLink` 为 nil 时不显示那一行。
    public init(copy: CLISettingsCopy, control: ControlGateSettings, socketPath: String, background: BackgroundServiceSettings,
                skills: SkillManagerModel, clientLink: ClientLinkPreference? = nil) {
        self.copy = copy
        self.control = control
        self.socketPath = socketPath
        self.background = background
        self.skills = skills
        self.clientLink = skills.clientLink != nil && copy.clientLink != nil ? clientLink : nil
        copyButton = UDButtonView(copy.interface.copyButton, style: .secondary)
        super.init(frame: .zero)

        enabled.onChange = { control.isEnabled = $0 }
        mutations.onChange = { control.allowMutations = $0 }
        launchAtLogin.onChange = { background.setLaunchAtLogin($0) }
        onDemand.onChange = { background.allowOnDemandLaunch = $0 }
        copyButton.onPress = { [weak self] in self?.copySocketPath() }

        let groups = [
            UDSettingsGroupView(title: copy.interface.title, rows: [], footer: copy.interface.footer),
            UDSettingsGroupView(title: copy.background.title, rows: [], footer: copy.background.footer),
            UDSettingsGroupView(title: copy.skills.title, rows: [], footer: copy.skills.footer),
        ]
        (interfaceGroup, backgroundGroup, skillsGroup) = (groups[0], groups[1], groups[2])
        let stack = UDDialogStack.group(groups, spacing: UDSettingsMetrics.groupSpacing)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak background] _ in
            // 保留上一次注册失败的说明：用户多半正是切去系统设置处理它，回来时不该看着它消失。
            MainActor.assumeIsolated { background?.refreshLoginItemStatus(preserveError: true) }
        }
        observation = UDObservation { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("不从 nib 加载") }

    isolated deinit { activation.map(NotificationCenter.default.removeObserver) }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        background.refreshLoginItemStatus()
        Task { [skills, clientLink] in
            await skills.load()
            if let clientLink { await skills.reconcileClientLink(enabled: clientLink.isEnabled()) }
        }
    }

    private func copySocketPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(socketPath, forType: .string)
        copyButton.title = copy.interface.copiedButton
        copiedReset?.cancel()
        copiedReset = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(2))) != nil, let self else { return }
            copyButton.title = copy.interface.copyButton
        }
    }

    private func render() {
        enabled.isOn = control.isEnabled
        mutations.isOn = control.allowMutations
        mutations.isEnabled = control.isEnabled
        launchAtLogin.isOn = background.launchAtLogin
        onDemand.isOn = background.allowOnDemandLaunch
        let startupError = control.startupError
        setRows(of: interfaceGroup, "interface", state: [startupError ?? ""]) { [copy, socketPath, enabled, mutations, copyButton] in
            let copy = copy.interface
            return [
                UDSettingsRowView(copy.enableLabel, hint: copy.enableHint, trailing: enabled),
                UDSettingsRowView(copy.mutationsLabel, hint: copy.mutationsHint, trailing: mutations),
                UDSettingsRowView(copy.socketLabel, hint: socketPath, hintStyle: .monospaced, trailing: copyButton),
            ] + (startupError.map { [UDSettingsNoteView(tone: .danger, text: $0)] } ?? [])
        }

        let note = backgroundNote
        setRows(of: backgroundGroup, "background", state: [note?.text ?? ""]) { [copy, launchAtLogin, onDemand] in
            let copy = copy.background
            return [
                UDSettingsRowView(copy.launchAtLoginLabel, hint: copy.launchAtLoginHint, trailing: launchAtLogin),
                UDSettingsRowView(copy.onDemandLabel, hint: copy.onDemandHint, trailing: onDemand),
            ] + (note.map { [UDSettingsNoteView(tone: $0.tone, text: $0.text)] } ?? [])
        }

        var state = [String(skills.didLoad), skills.lastError ?? ""]
        for target in skills.availableTargets { state.append("\(target) \(skills.status(for: target)) \(skills.isBusy(target))") }
        if let clientLink { state.append("\(skills.clientLinkStatus) \(skills.clientLinkBusy) \(clientLink.isEnabled())") }
        setRows(of: skillsGroup, "skills", state: state) { [weak self] in self?.skillRows() ?? [] }
    }

    private func setRows(of group: UDSettingsGroupView?, _ key: String, state: [String], rows: () -> [NSView]) {
        guard shown[key] != state else { return }
        shown[key] = state
        group?.setRows(rows())
    }

    private var backgroundNote: (tone: UDSettingsTone, text: String)? {
        if let error = background.loginItemError { return (.danger, error) }
        if background.needsLoginItemApproval { return (.warning, copy.background.approvalPending) }
        if background.loginItemStatus == .notFound { return (.muted, copy.background.notRegistered) }
        return nil
    }

    // MARK: - 技能

    private func skillRows() -> [NSView] {
        let copy = copy.skills
        var rows: [NSView]
        if !skills.didLoad {
            rows = [UDSettingsEmptyRowView(symbol: "magnifyingglass", text: copy.detecting)]
        } else if skills.availableTargets.isEmpty {
            rows = [UDSettingsEmptyRowView(symbol: "sparkles", text: copy.noTools)]
        } else {
            rows = skills.availableTargets.map(targetRow)
        }
        if let clientLink, let copy = self.copy.clientLink {
            let toggle = UDToggleView(isOn: clientLink.isEnabled()) { [skills] value in
                clientLink.setEnabled(value)
                Task { await skills.setClientLinkEnabled(value) }
            }
            toggle.isEnabled = !skills.clientLinkBusy
            rows.append(UDSettingsRowView(copy.label, hint: copy.hint(for: skills.clientLinkStatus), trailing: toggle))
        }
        if let error = skills.lastError { rows.append(UDSettingsNoteView(tone: .danger, text: error)) }
        return rows
    }

    private func targetRow(_ target: SkillTarget) -> NSView {
        let copy = copy.skills, status = skills.status(for: target), busy = skills.isBusy(target)
        var trailing: [NSView] = []
        // 已安装不挂徽标：右侧已经有「卸载」，状态一目了然。
        if case .installed = status {} else {
            trailing.append(UDBadgeView(chip: copy.statusLabels.text(for: status), tint: NSColor(UControlSettingsSections.pillColor(for: status))))
        }
        if status.canInstall {
            trailing.append(UDButtonView(copy.installButton, isLoading: busy) { [skills] in Task { await skills.install(target) } })
        } else if status.canUninstall {
            trailing.append(UDButtonView(copy.uninstallButton, style: .secondary, isLoading: busy) { [skills] in Task { await skills.uninstall(target) } })
        }
        (trailing.last as? UDButtonView)?.isEnabled = !busy
        return UDSettingsListRowView(icon: .symbol(target.iconSystemName), tint: NSColor(UControlSettingsSections.tint(for: status)),
                                     title: target.displayName, subtitle: status.conflictReason ?? copy.statusHints.text(for: status), trailing: trailing)
    }
}

#endif
