#if os(macOS)

import AppKit
import UControlKit
import UDesignKit
import XCTest
@testable import UControlKitUI

/// AppKit 版「命令行与技能」三段：开关写回设置，关掉接口时写入开关跟着禁用，出错多一行提示。
@MainActor
@available(macOS 15.0, *)
final class UControlSettingsSectionsViewTests: XCTestCase {
    private final class LoginItem: BackgroundServiceSettings.LoginItemServicing {
        var status: BackgroundServiceSettings.LoginItemStatus = .notRegistered
        func register() throws { status = .requiresApproval }
        func unregister() throws { status = .notRegistered }
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func settle() async { for _ in 0..<5 { await Task.yield(); try? await Task.sleep(for: .milliseconds(5)) } }

    func testTogglesWriteBackAndNotesAppear() async throws {
        let suite = "UControlSettingsSectionsViewTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let control = ControlGateSettings(keys: .init(enabled: "e", allowMutations: "m"), defaults: defaults)
        let background = BackgroundServiceSettings(loginItemIdentifier: "x", defaults: defaults, loginItemService: LoginItem())
        let texts = CLISettingsCopy.StatusTexts(notInstalled: "", installed: "", brokenLink: "", conflict: "")
        let copy = CLISettingsCopy(
            interface: .init(title: "接口", footer: nil, enableLabel: "启用", enableHint: "说明", mutationsLabel: "写入", mutationsHint: "说明",
                             socketLabel: "地址", copyButton: "复制", copiedButton: "已复制"),
            background: .init(title: "后台", footer: nil, launchAtLoginLabel: "登录启动", launchAtLoginHint: "", onDemandLabel: "按需", onDemandHint: "",
                              approvalPending: "等待批准", notRegistered: "未注册"),
            skills: .init(title: "技能", footer: nil, detecting: "检测中", noTools: "没有工具", installButton: "安装", uninstallButton: "卸载",
                          statusLabels: texts, statusHints: texts))
        let view = UControlSettingsSectionsView(copy: copy, control: control, socketPath: "/tmp/x.sock", background: background,
                                                skills: SkillManagerModel(installers: []))
        view.frame = NSRect(x: 0, y: 0, width: 420, height: 700)
        view.layoutSubtreeIfNeeded()
        let toggles = all(UDToggleView.self, in: view)
        XCTAssertEqual(toggles.count, 4)
        XCTAssertEqual(toggles.map { $0.accessibilityLabel() }, ["启用", "写入", "登录启动", "按需"])
        XCTAssertFalse(toggles[1].isEnabled)
        toggles[0].performClick(nil)
        XCTAssertTrue(control.isEnabled)
        await settle()
        XCTAssertTrue(toggles[1].isEnabled)
        XCTAssertFalse(all(UDLabel.self, in: view).contains { $0.text == "等待批准" })
        toggles[2].performClick(nil)
        await settle()
        XCTAssertTrue(all(UDLabel.self, in: view).contains { $0.text == "等待批准" })
        XCTAssertTrue(all(UDLabel.self, in: view).contains { $0.text == "检测中" })
    }
}

#endif
