import SwiftUI
import XCTest
@testable import UDesignKit

/// 示例数据不再是默认值：产品界面里忘了传数据会静悄悄显示假服务器 / 假对话。
/// 新入口要求显式传数据；旧入口（不传、传 nil）保留并标 deprecated，行为照旧，下游照常编译。
@MainActor
final class UDSampleDataInitTests: XCTestCase {
    func testStatusBarItemsInitUsesGivenItemsOnly() {
        let item = UDFooterItem(systemImage: "clock", color: .red, label: "12:00")
        let bar = UDStatusBar(items: [item])
        XCTAssertEqual(bar.leading.map(\.label), ["12:00"])
        XCTAssertTrue(bar.trailing.isEmpty)
    }

    func testSessionsDropdownUsesGivenSessions() {
        let dropdown = UDSessionsDropdown(sessions: [UDChatSessionItem(title: "A", preview: "a", updated: "now")])
        XCTAssertEqual(dropdown.sessions.map(\.title), ["A"])
    }

    /// 标 deprecated 只为不在测试里刷警告；XCTest 照常发现并运行它。
    @available(*, deprecated)
    func testDeprecatedEntryPointsStillFillTheSampleData() {
        let (bar, nilBar, explicitBar, dropdown, dropdownWithAction) = Self.legacyCalls()
        XCTAssertEqual(bar.leading.map(\.label), UDStatusBar.sampleLeading.map(\.label))
        XCTAssertEqual(bar.trailing.map(\.label), UDStatusBar.sampleTrailing.map(\.label))
        XCTAssertEqual(nilBar.leading.map(\.label), UDStatusBar.sampleLeading.map(\.label))
        XCTAssertEqual(explicitBar.leading.map(\.label), ["x"], "旧入口传了 items 照旧只用传入的")
        XCTAssertTrue(explicitBar.trailing.isEmpty)
        XCTAssertEqual(dropdown.sessions.map(\.title), [UDChatSessionItem].sample.map(\.title))
        XCTAssertEqual(dropdownWithAction.sessions.map(\.title), [UDChatSessionItem].sample.map(\.title))
    }

    /// 旧写法逐个调一遍。
    @available(*, deprecated)
    private static func legacyCalls() -> (UDStatusBar, UDStatusBar, UDStatusBar, UDSessionsDropdown, UDSessionsDropdown) {
        let optionalItems: [UDFooterItem]? = [UDFooterItem(systemImage: "clock", color: .red, label: "x")]
        return (UDStatusBar(), UDStatusBar(items: nil), UDStatusBar(items: optionalItems),
                UDSessionsDropdown(), UDSessionsDropdown {})
    }
}
