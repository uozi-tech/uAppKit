#if canImport(AppKit)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// 暗夜下的蓝色强调色（2026-12-22）：文字图标用亮一档的蓝，淡底和描边也是蓝的，看得出选了什么颜色，又都看得清；
/// 主操作是实心主蓝 + 白字。日间和其余强调色照旧。
@MainActor
final class UDDarkBlueAccentTests: XCTestCase {
    private typealias RGB = (r: CGFloat, g: CGFloat, b: CGFloat)
    private let blue = UD.accentPalette(for: .blue)
    private let surfaces: [(String, Color)] = [
        ("bg", UD.bg), ("panel", UD.panel), ("overlay", UD.overlay), ("overlayHi", UD.overlayHi),
    ]

    func testTextTintAndLineStayBlue() throws {
        let slots: [(String, Color)] = [
            ("ink", blue.ink), ("soft", blue.soft), ("tint", blue.tint), ("tintHover", blue.tintHover),
            ("tintPressed", blue.tintPressed), ("tintDisabled", blue.tintDisabled),
            ("rowSelected", blue.rowSelected), ("divider", blue.divider), ("line", blue.line),
            ("accentInkDefault", UD.accentInkDefault),
            ("rowSelectedDefault", UD.rowSelectedDefault),
        ]
        for (name, color) in slots {
            let c = try resolve(color, .darkAqua).rgb
            XCTAssertGreaterThan(c.b - c.r, 0.3, "暗夜的 \(name) 要看得出是蓝色")
        }
        let onAction = try resolve(blue.actionInk, .darkAqua).rgb
        XCTAssertEqual(min(onAction.r, onAction.g, onAction.b), 1, accuracy: 0.004, "实心蓝上压白字")
    }

    /// 实心蓝上压的是白字：默认、悬停、按下都要看得清。
    func testWhiteReadsOnEverySolidBlue() throws {
        let fills: [(String, Color)] = [
            ("accent", blue.accent), ("hover", blue.hover), ("pressed", blue.pressed),
            ("action", blue.action), ("actionHover", blue.actionHover), ("actionPressed", blue.actionPressed),
        ]
        for (name, fill) in fills {
            let c = try resolve(fill, .darkAqua)
            XCTAssertEqual(c.a, 1, accuracy: 0.001, "\(name) 应是实心底")
            XCTAssertGreaterThan(c.rgb.b - c.rgb.r, 0.3, "\(name) 应仍是蓝色")
            XCTAssertGreaterThanOrEqual(contrast((1, 1, 1), c.rgb), 4.5, "白字压在 \(name) 上")
        }
    }

    /// 选中 / 强调底上的字，以及状态描边，在各层底色上都看得清。
    func testInkAndLineReadOnEverySurface() throws {
        let ink = try resolve(blue.ink, .darkAqua).rgb
        for (name, surface) in surfaces {
            let base = try resolve(surface, .darkAqua).rgb
            for (tintName, tint) in [("soft", blue.soft), ("tint", blue.tint), ("tintHover", blue.tintHover),
                                     ("tintPressed", blue.tintPressed), ("rowSelected", blue.rowSelected)] {
                let fill = composite(try resolve(tint, .darkAqua), over: base)
                XCTAssertGreaterThanOrEqual(contrast(ink, fill), 4.5, "\(tintName) 叠在 \(name) 上的字")
            }
            XCTAssertGreaterThanOrEqual(contrast(ink, base), 6, "字直接放在 \(name) 上")
            let line = composite(try resolve(blue.line, .darkAqua), over: base)
            XCTAssertGreaterThanOrEqual(contrast(line, base), 3, "描边画在 \(name) 上")
        }
    }

    /// 选中底要和普通悬停（中性灰）分得开：带明显的蓝。
    func testSelectionStandsOutFromHover() throws {
        for (name, surface) in surfaces {
            let base = try resolve(surface, .darkAqua).rgb
            let hover = composite(try resolve(UD.panelHover, .darkAqua), over: base)
            for (tintName, tint) in [("tint", blue.tint), ("rowSelected", blue.rowSelected)] {
                let fill = composite(try resolve(tint, .darkAqua), over: base)
                XCTAssertGreaterThan((fill.b - fill.r) - (hover.b - hover.r), 40.0 / 255, "\(name) 上 \(tintName) 与悬停")
            }
        }
    }

    /// 日间的蓝不变：字和描边是主色，主操作是淡蓝底 + 蓝字。
    func testLightBlueKeepsTintedAction() throws {
        let base = try resolve(blue.accent, .aqua).rgb
        for (name, color) in [("ink", blue.ink), ("line", blue.line), ("actionInk", blue.actionInk)] {
            assertEqual(try resolve(color, .aqua).rgb, base, name)
        }
        let action = try resolve(blue.action, .aqua), tint = try resolve(blue.tint, .aqua)
        assertEqual(action.rgb, tint.rgb, "action")
        XCTAssertEqual(action.a, 0.14, accuracy: 0.002)
    }

    /// 选了别的强调色时，暗夜仍按原来的染色：主操作底 = 淡底，字 = 该色的文字色。
    func testOtherAccentsKeepTheirHueInDark() throws {
        for accent in AccentColor.allCases where accent != .blue {
            let palette = UD.accentPalette(for: accent)
            let base = try resolve(palette.accent, .darkAqua).rgb
            for (name, color) in [("tint", palette.tint), ("rowSelected", palette.rowSelected),
                                  ("line", palette.line), ("action", palette.action)] {
                assertEqual(try resolve(color, .darkAqua).rgb, base, "\(accent.rawValue).\(name)")
            }
            assertEqual(try resolve(palette.actionInk, .darkAqua).rgb, try resolve(palette.ink, .darkAqua).rgb,
                        "\(accent.rawValue).actionInk")
        }
    }

    // MARK: - 取色与对比度

    private func assertEqual(_ a: RGB, _ b: RGB, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.r, b.r, accuracy: 0.003, message, file: file, line: line)
        XCTAssertEqual(a.g, b.g, accuracy: 0.003, message, file: file, line: line)
        XCTAssertEqual(a.b, b.b, accuracy: 0.003, message, file: file, line: line)
    }

    private func composite(_ c: (rgb: RGB, a: CGFloat), over base: RGB) -> RGB {
        (c.rgb.r * c.a + base.r * (1 - c.a), c.rgb.g * c.a + base.g * (1 - c.a), c.rgb.b * c.a + base.b * (1 - c.a))
    }

    /// WCAG 2 对比度。
    private func contrast(_ a: RGB, _ b: RGB) -> CGFloat {
        func luminance(_ c: RGB) -> CGFloat {
            func linear(_ x: CGFloat) -> CGFloat { x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
        }
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private func resolve(_ color: Color, _ name: NSAppearance.Name) throws -> (rgb: RGB, a: CGFloat) {
        let appearance = try XCTUnwrap(NSAppearance(named: name))
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance { resolved = NSColor(color).usingColorSpace(.sRGB) }
        let c = try XCTUnwrap(resolved, "在 \(name.rawValue) 下解析不出 sRGB 颜色")
        return ((c.redComponent, c.greenComponent, c.blueComponent), c.alphaComponent)
    }
}
#endif
