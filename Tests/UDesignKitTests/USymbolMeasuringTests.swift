#if canImport(AppKit)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// 图标的墨迹要光栅化一遍才量得出来：用不到的不量，用得到的先在后台量好。
@MainActor
final class USymbolMeasuringTests: XCTestCase {
    /// 与文字同行的图标只看排版框：尺寸和量过墨迹的一致，但不去量墨迹。
    func testLayoutSizeDoesNotMeasureInk() throws {
        let name = "tray.and.arrow.down.fill"
        XCTAssertFalse(USymbolMetrics.hasMeasuredInk(name), "前置：别的用例没量过这个符号")
        let size = UDNativeDrawing.symbolSize(name, size: 13, weight: .regular)
        XCTAssertFalse(USymbolMetrics.hasMeasuredInk(name), "只要尺寸也光栅化了一遍")
        let fit = try XCTUnwrap(USymbolMetrics.fitted(name, size: 13, weight: .regular, box: nil))
        XCTAssertEqual(size, fit.frame)
        XCTAssertEqual(UDNativeDrawing.symbolSize("udesignkit.test.no-such-symbol", size: 13, weight: .regular), .zero)
    }

    /// 图标钮建好就在后台量，等真正画出来时已经有了。
    func testIconButtonsPrepareInBackground() {
        let name = "tray.and.arrow.up.fill"
        XCTAssertFalse(USymbolMetrics.hasMeasuredInk(name), "前置：别的用例没量过这个符号")
        let button = UDIconButtonView(systemImage: name, accessibilityName: "收件")
        let deadline = Date(timeIntervalSinceNow: 5)
        while Date() < deadline, !USymbolMetrics.hasMeasuredInk(name) { usleep(2000) }
        XCTAssertTrue(USymbolMetrics.hasMeasuredInk(name), "没有提前量")
        withExtendedLifetime(button) {}
    }
}
#endif
