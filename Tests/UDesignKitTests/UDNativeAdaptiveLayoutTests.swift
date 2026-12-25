#if canImport(AppKit)
import AppKit
import XCTest
@testable import UDesignKit

/// AppKit 版控件的自适应：跟着容器宽度、文案长短、书写方向走。SwiftUI 自带的这些行为，原生版要自己保证。
@MainActor
final class UDNativeAdaptiveLayoutTests: XCTestCase {
    private static let long = "Automatically synchronise all connected workspaces — 自动同步所有已连接的工作区 — Automatisch synchronisieren"

    /// 贴着容器左右两边（右边可留空）、顶端对齐。
    private func place(_ view: NSView, width: CGFloat) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 200))
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
        ])
        container.layoutSubtreeIfNeeded()
        return container
    }

    private var textControls: [(String, NSView)] {
        [
            ("按钮", UDButtonView(Self.long, systemImage: "plus", trailingHint: "⌘↵")),
            ("进行中", UDButtonView(Self.long, isLoading: true)),
            ("文字链", UDButtonView(Self.long, style: .link)),
            ("勾选框", UDCheckboxView(Self.long)),
            ("胶囊", UDPillToggleView(Self.long, hint: Self.long)),
            ("分段", UDSegmentedView(selection: 0, options: [(0, Self.long), (1, "预览")])),
        ]
    }

    func testLongTextStaysInsideNarrowContainer() {
        for (name, view) in textControls {
            _ = place(view, width: 180)
            XCTAssertLessThanOrEqual(view.frame.maxX, 180.5, "\(name) 超出容器")
            XCTAssertGreaterThan(view.frame.width, 170, "\(name) 没有用足可用宽度")
            for child in view.subviews {
                XCTAssertTrue(view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(child.frame), "\(name) 的子视图越界：\(child.frame)")
            }
        }
    }

    /// 长文字不能顶住窗口：用户要能把窗口拖窄，变宽后再恢复完整。
    func testLongTextDoesNotStopWindowFromShrinking() {
        for (name, view) in textControls {
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1600, height: 200),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = place(view, width: 1600)
            window.layoutIfNeeded()
            let full = view.frame.width
            window.setContentSize(NSSize(width: 200, height: 200))
            window.layoutIfNeeded()
            XCTAssertEqual(window.contentView?.frame.width ?? 0, 200, accuracy: 1, "\(name) 顶住了窗口")
            XCTAssertLessThanOrEqual(view.frame.width, 200.5, name)
            window.setContentSize(NSSize(width: 1600, height: 200))
            window.layoutIfNeeded()
            XCTAssertEqual(view.frame.width, full, accuracy: 1, "\(name) 变宽后没有恢复")
        }
    }

    func testCheckboxWrapsAndGrowsTallerWhenNarrow() {
        let checkbox = UDCheckboxView(Self.long)
        let container = place(checkbox, width: 1600)
        let oneLine = checkbox.frame.height
        XCTAssertEqual(oneLine, 16, accuracy: 1)
        container.setFrameSize(NSSize(width: 200, height: 200))
        container.needsLayout = true
        container.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(checkbox.frame.height, oneLine * 2.5)
        container.setFrameSize(NSSize(width: 1600, height: 200))
        container.needsLayout = true
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(checkbox.frame.height, oneLine, accuracy: 1, "变宽后没有收回一行")
    }

    func testContentChangesResizeTheControl() {
        let button = UDButtonView("保存")
        let container = place(button, width: 600)
        func width() -> CGFloat {
            container.layoutSubtreeIfNeeded()
            return button.frame.width
        }
        let short = width()
        button.title = "Alle Änderungen speichern"
        let german = width()
        XCTAssertGreaterThan(german, short + 50)
        button.isLoading = true
        XCTAssertEqual(width(), german + 16, accuracy: 1)
        button.isLoading = false
        button.trailingHint = "⌘S"
        XCTAssertGreaterThan(width(), german + 16)

        let segmented = UDSegmentedView(selection: 0, options: [(0, "日"), (1, "周")])
        let holder = place(segmented, width: 600)
        let two = segmented.frame.width
        segmented.options = [(0, "日"), (1, "周"), (2, "月")]
        holder.layoutSubtreeIfNeeded()
        XCTAssertEqual(segmented.frame.width, two + 56, accuracy: 1)
        XCTAssertEqual(segmented.subviews.count, 3)
    }

    /// 宽度不够时先压最长的，短的那段仍要读得全，更不能压成 0。
    func testSegmentsShrinkLongestFirst() {
        XCTAssertEqual(UDSegmentLayout.widths(ideal: [300, 56, 56], total: 200), [88, 56, 56])
        XCTAssertEqual(UDSegmentLayout.widths(ideal: [300, 200, 56], total: 256), [100, 100, 56])
        XCTAssertEqual(UDSegmentLayout.widths(ideal: [56, 56], total: 60), [30, 30])
    }

    func testSliderFillsAvailableWidth() {
        let slider = UDSliderView(value: 0.5, valueLabel: { "\($0)" })
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
        slider.frame = container.bounds
        slider.autoresizingMask = [.width]
        container.addSubview(slider)
        let wide = slider.value(at: 168)
        container.setFrameSize(NSSize(width: 200, height: 40))
        XCTAssertEqual(slider.frame.width, 200)
        XCTAssertEqual(wide, 0.5, accuracy: 0.001)
        XCTAssertEqual(slider.value(at: 68), 0.5, accuracy: 0.001, "变窄后取值没有按新轨道宽换算")
    }

    func testRightToLeftMirrorsSegmentsStepperAndSlider() {
        let segmented = UDSegmentedView(selection: 0, options: [(0, "一"), (1, "二")])
        segmented.userInterfaceLayoutDirection = .rightToLeft
        _ = place(segmented, width: 400)
        XCTAssertGreaterThan(segmented.subviews[0].frame.minX, segmented.subviews[1].frame.minX)

        let stepper = UDStepperView(value: 1, in: 0...9)
        stepper.userInterfaceLayoutDirection = .rightToLeft
        _ = place(stepper, width: 400)
        XCTAssertGreaterThan(stepper.subviews[0].frame.minX, stepper.subviews[1].frame.minX)

        let slider = UDSliderView(value: 0)
        slider.userInterfaceLayoutDirection = .rightToLeft
        slider.frame = NSRect(x: 0, y: 0, width: 320, height: 20)
        XCTAssertEqual(slider.value(at: 10), 1)
        XCTAssertEqual(slider.value(at: 310), 0)
    }
}
#endif
