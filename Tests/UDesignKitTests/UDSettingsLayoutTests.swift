#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// 设置页组件的自适应：窄窗口、长中文、长英文都要折行、不越界，控件不被挤掉。
@MainActor
final class UDSettingsLayoutTests: XCTestCase {
    private static let hints = [
        "后台实例不弹窗口，也不显示 Dock 图标。合盖仍会睡眠。要合盖使用，请接上电源和外接显示器，并在系统设置里允许后台运行。",
        "Automatically synchronises every connected workspace in the background, even while the window is closed.",
    ]

    private func size(_ view: some View, width: CGFloat) -> CGSize {
        let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
        return host.fittingSize
    }

    private struct FrameKey: PreferenceKey {
        static let defaultValue: CGRect = .zero
        static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = value == .zero ? nextValue() : value }
    }

    private func controlFrame(hint: String, width: CGFloat) -> CGRect {
        var frame = CGRect.zero
        let view = UDSettingsRow(label: "允许已配对的设备开通主人的其它设备", hint: hint) {
            UDToggle(.constant(true)).background {
                GeometryReader { Color.clear.preference(key: FrameKey.self, value: $0.frame(in: .named("row"))) }
            }
        }
        .coordinateSpace(.named("row"))
        .onPreferenceChange(FrameKey.self) { value in MainActor.assumeIsolated { frame = value } }
        .frame(width: width)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: width, height: 400)
        host.layoutSubtreeIfNeeded()
        return frame
    }

    func testRowWrapsInsteadOfOverflowing() {
        for hint in Self.hints {
            var previous: CGFloat = 0
            for width: CGFloat in [640, 360, 240] {
                let row = size(UDSettingsRow(label: "后台运行", hint: hint) { UDToggle(.constant(true)) }, width: width)
                XCTAssertEqual(row.width, width, accuracy: 0.5)
                XCTAssertGreaterThanOrEqual(row.height, previous, "越窄行越高：\(width)")
                previous = row.height
                let control = controlFrame(hint: hint, width: width)
                XCTAssertEqual(control.width, 40, accuracy: 0.5, "开关不被压缩：\(width)")
                XCTAssertEqual(control.maxX, width - UDSettingsMetrics.rowInset, accuracy: 0.5, "开关贴右：\(width)")
            }
        }
    }

    /// 行间不画线，靠间距分组：两行文字之间要明显大于行内标题与说明之间。
    func testGapBetweenRowsIsLargerThanWithinRow() {
        XCTAssertGreaterThanOrEqual(UDSettingsMetrics.rowPadding * 2, UDSettingsMetrics.textGap * 4)
        XCTAssertGreaterThan(UDSettingsMetrics.groupSpacing, UDSettingsMetrics.rowPadding * 2)
    }

    @available(macOS 15.0, *)
    func testGroupHeightIsRowsPlusCardPadding() {
        func row(_ label: String) -> some View { UDSettingsRow(label: label) { EmptyView() } }
        let rows = size(VStack(spacing: 0) { row("一"); row("二") }, width: 400).height
        let group = size(UDSettingsGroup(title: nil) { row("一"); row("二") }, width: 400).height
        XCTAssertEqual(group, rows + UDSettingsMetrics.cardPadding * 2, accuracy: 0.5)
        XCTAssertEqual(size(UDSettingsGroup(title: nil) { if false { row("一") } }, width: 400).height, 0, accuracy: 0.5, "没有行就不画空卡片")
    }
}
#endif
