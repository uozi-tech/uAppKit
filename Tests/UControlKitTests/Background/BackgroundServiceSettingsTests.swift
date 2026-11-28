#if os(macOS)

import Foundation
import XCTest
@testable import UControlKit

/// 登录项开关以系统状态为准，defaults 只是镜像（两个 app 原先各有一份同样的用例）。
@MainActor
final class BackgroundServiceSettingsTests: XCTestCase {
    private final class MockService: BackgroundServiceSettings.LoginItemServicing {
        var status: BackgroundServiceSettings.LoginItemStatus
        var registerError: Error?
        var unregisterError: Error?
        var statusAfterRegister: BackgroundServiceSettings.LoginItemStatus?

        init(status: BackgroundServiceSettings.LoginItemStatus) { self.status = status }

        func register() throws {
            if let registerError { throw registerError }
            if let statusAfterRegister { status = statusAfterRegister }
        }

        func unregister() throws {
            if let unregisterError { throw unregisterError }
            status = .notRegistered
        }
    }

    private struct TestError: LocalizedError {
        var errorDescription: String? { "Operation not permitted" }
    }

    private func defaults() -> UserDefaults {
        let suite = "BackgroundServiceSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func settings(_ service: MockService, defaults: UserDefaults? = nil) -> BackgroundServiceSettings {
        BackgroundServiceSettings(
            loginItemIdentifier: "com.uozi.uTable.BackgroundLauncher",
            defaults: defaults ?? self.defaults(),
            loginItemService: service)
    }

    func testKeysAreFrozen() {
        XCTAssertEqual(BackgroundServiceSettings.Keys.launchAtLogin, "background.launchAtLogin")
        XCTAssertEqual(BackgroundServiceSettings.Keys.allowOnDemandLaunch, "background.allowOnDemandLaunch")
    }

    func testRegisterFailureRollsToggleAndPersistedValueBack() {
        let service = MockService(status: .notRegistered)
        service.registerError = TestError()
        let defaults = defaults()
        let settings = settings(service, defaults: defaults)

        settings.setLaunchAtLogin(true)

        XCTAssertFalse(settings.launchAtLogin)
        XCTAssertFalse(defaults.bool(forKey: "background.launchAtLogin"))
        XCTAssertEqual(settings.loginItemError, "无法启用登录后台启动：Operation not permitted")
    }

    func testRequiresApprovalIsDistinctFromFailure() {
        let service = MockService(status: .notRegistered)
        service.statusAfterRegister = .requiresApproval
        let settings = settings(service)

        settings.setLaunchAtLogin(true)

        XCTAssertTrue(settings.launchAtLogin)
        XCTAssertTrue(settings.needsLoginItemApproval)
        XCTAssertNil(settings.loginItemError)
    }

    func testRefreshTracksExternalSystemStatus() {
        let service = MockService(status: .enabled)
        let settings = settings(service)
        XCTAssertTrue(settings.launchAtLogin)

        service.status = .notRegistered
        settings.refreshLoginItemStatus()

        XCTAssertFalse(settings.launchAtLogin)
        XCTAssertEqual(settings.loginItemStatus, .notRegistered)
    }

    func testUnregisterFailureKeepsSystemEnabledState() {
        let service = MockService(status: .enabled)
        service.unregisterError = TestError()
        let settings = settings(service)

        settings.setLaunchAtLogin(false)

        XCTAssertTrue(settings.launchAtLogin)
        XCTAssertEqual(settings.loginItemStatus, .enabled)
        XCTAssertNotNil(settings.loginItemError)
    }

    /// 按需启动开关原样读写已发版的 key。
    func testOnDemandSwitchPersistsUnderTheShippedKey() {
        let defaults = defaults()
        defaults.set(true, forKey: "background.allowOnDemandLaunch")
        let settings = settings(MockService(status: .notRegistered), defaults: defaults)
        XCTAssertTrue(settings.allowOnDemandLaunch)
        settings.allowOnDemandLaunch = false
        XCTAssertEqual(defaults.object(forKey: "background.allowOnDemandLaunch") as? Bool, false)
    }

    // MARK: - 失败文案

    private func failingSettings(messages: BackgroundServiceSettings.Messages,
                                 enabled: Bool) -> BackgroundServiceSettings {
        let service = MockService(status: enabled ? .enabled : .notRegistered)
        service.registerError = TestError()
        service.unregisterError = TestError()
        return BackgroundServiceSettings(loginItemIdentifier: "com.uozi.uTable.BackgroundLauncher",
                                         defaults: defaults(), loginItemService: service, messages: messages)
    }

    /// 整句由调用方给：原因插在句子中间，不再只能接在前缀后面。
    func testWholeSentenceMessagesPlaceTheReasonWhereverTheSentenceWants() {
        let messages = BackgroundServiceSettings.Messages(
            enableFailed: { "Login item (\($0)) could not be enabled." },
            disableFailed: { "Login item (\($0)) could not be disabled." })

        let enabling = failingSettings(messages: messages, enabled: false)
        enabling.setLaunchAtLogin(true)
        XCTAssertEqual(enabling.loginItemError, "Login item (Operation not permitted) could not be enabled.")

        let disabling = failingSettings(messages: messages, enabled: true)
        disabling.setLaunchAtLogin(false)
        XCTAssertEqual(disabling.loginItemError, "Login item (Operation not permitted) could not be disabled.")
    }

    /// 老写法：传了前缀就照旧「前缀 + 原因」。
    func testLegacyPrefixesStillConcatenate() {
        let messages = BackgroundServiceSettings.Messages(enableFailedPrefix: "On: ", disableFailedPrefix: "Off: ")
        XCTAssertNil(messages.enableFailed)
        XCTAssertNil(messages.disableFailed)

        let enabling = failingSettings(messages: messages, enabled: false)
        enabling.setLaunchAtLogin(true)
        XCTAssertEqual(enabling.loginItemError, "On: Operation not permitted")

        let disabling = failingSettings(messages: messages, enabled: true)
        disabling.setLaunchAtLogin(false)
        XCTAssertEqual(disabling.loginItemError, "Off: Operation not permitted")
    }

    /// 默认文案是整句（带插值的本地化 key），只给一边前缀时另一边仍是整句。
    func testDefaultMessagesAreWholeSentences() {
        let defaults = BackgroundServiceSettings.Messages()
        XCTAssertNotNil(defaults.enableFailed)
        XCTAssertNotNil(defaults.disableFailed)
        XCTAssertEqual(defaults.disableFailedMessage("x"), "无法关闭登录后台启动：x")

        let mixed = BackgroundServiceSettings.Messages(enableFailedPrefix: "On: ")
        XCTAssertEqual(mixed.enableFailedMessage("x"), "On: x")
        XCTAssertEqual(mixed.disableFailedMessage("x"), "无法关闭登录后台启动：x")
    }

    /// 整句 key 进了字符串表，各语言都把原因放进句子里。
    func testWholeSentenceKeysAreLocalizedWithTheReasonPlaceholder() throws {
        for language in ["en", "ja", "ko", "zh-Hant"] {
            let path = try XCTUnwrap(ModuleBundle.bundle.path(forResource: "Localizable", ofType: "strings",
                                                              inDirectory: nil, forLocalization: language),
                                     "缺 \(language) 的字符串表")
            let table = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
            for key in ["无法启用登录后台启动：%@", "无法关闭登录后台启动：%@"] {
                let value = try XCTUnwrap(table[key], "\(language) 缺 \(key)")
                XCTAssertTrue(value.contains("%@"), "\(language) 的 \(key) 没有原因占位符")
            }
        }
    }
}

#endif
