#if canImport(AppKit)
import AppKit
import Observation
import SwiftUI
import XCTest
@testable import UDesignKit

/// AppKit 版基础控件（`UDButtonView` …）：尺寸与 SwiftUI 版一致，用户操作才回调，状态读得出来。
/// 类名排在 `UDDropdownAccessibilityTests` 之后，原因见 `UDSelfDrawnControlsAccessibilityTests`。
@MainActor
final class UDNativeControlsTests: XCTestCase {
    private func waitUntil(_ condition: () -> Bool) -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        return condition()
    }

    // MARK: - 与 SwiftUI 版同尺寸

    /// 两版并存期间同一界面可能新旧混排，尺寸不一致会错位。
    func testSizesMatchSwiftUIVersions() {
        let options = [(value: 0, label: "编辑"), (value: 1, label: "Split View"), (value: 2, label: "预览")]
        let cases: [(String, NSView, AnyView)] = [
            ("按钮", UDButtonView("新建服务器"), AnyView(UDButton(title: "新建服务器") {})),
            ("矮按钮", UDButtonView("Save", style: .secondary, height: 26),
             AnyView(UDButton(title: "Save", style: .secondary, height: 26) {})),
            ("带图标", UDButtonView("新建", systemImage: "plus"), AnyView(UDButton(title: "新建", systemImage: "plus") {})),
            ("带键位", UDButtonView("取消", trailingHint: "esc"), AnyView(UDButton(title: "取消", trailingHint: "esc") {})),
            ("进行中", UDButtonView("创建中…", isLoading: true), AnyView(UDButton(title: "创建中…", isLoading: true) {})),
            ("文字链", UDButtonView("了解更多", style: .link), AnyView(UDButton(title: "了解更多", style: .link) {})),
            ("图标钮", UDIconButtonView(systemImage: "pencil"), AnyView(UDIconButton(systemImage: "pencil") {})),
            ("自绘图标钮", UDGlyphButtonView(icon: .sf("gearshape")), AnyView(UDGlyphButton(icon: .sf("gearshape")) {})),
            ("开关", UDToggleView(), AnyView(UDToggle(.constant(false)))),
            ("勾选框", UDCheckboxView("NOT NULL"), AnyView(UDCheckbox("NOT NULL", isOn: .constant(false)))),
            ("纯方块", UDCheckboxView(boxSize: 22), AnyView(UDCheckbox(isOn: .constant(false), size: 22))),
            ("三态", UDTriCheckboxView(), AnyView(UDTriCheckbox(state: .off) {})),
            ("胶囊", UDPillToggleView("SELECT", hint: "读取数据"),
             AnyView(UDPillToggle(label: "SELECT", hint: "读取数据", isOn: false) {})),
            ("分段", UDSegmentedView(selection: 0, options: options),
             AnyView(UDSegmented(selection: .constant(0), options: options))),
            ("步进器", UDStepperView(value: 1, in: 0...9), AnyView(UDStepper(value: .constant(1), in: 0...9))),
        ]
        for (name, native, swiftUI) in cases {
            let expected = NSHostingController(rootView: swiftUI).sizeThatFits(in: CGSize(width: 1000, height: 1000))
            let actual = native.fittingSize
            // 带图标的放宽到 2pt：SwiftUI 把符号宽度取整的规则没有公开，逐个符号差 1–2pt。
            XCTAssertEqual(actual.width, expected.width, accuracy: 2, "\(name) 宽")
            XCTAssertEqual(actual.height, expected.height, accuracy: 1, "\(name) 高")
        }
    }

    /// 禁用只压暗一次，且旋钮透出轨道色（SwiftUI 版实测：轨道 (0.59, 0.76, 1)、旋钮 (0.77, 0.87, 1)）。
    func testDisabledToggleIsDimmedLikeSwiftUI() throws {
        let original = AccentState.shared.selected
        defer { AccentState.shared.selected = original }
        AccentState.shared.selected = .blue
        let toggle = UDToggleView(isOn: true)
        toggle.isEnabled = false
        let window = host(toggle)
        defer { window.orderOut(nil) }
        XCTAssertEqual(try pixel(of: toggle, at: CGPoint(x: 6, y: 12)).alphaComponent, 0.45, accuracy: 0.02)
        let knob = try pixel(of: toggle, at: CGPoint(x: 28, y: 12))
        XCTAssertEqual(knob.alphaComponent, 1 - 0.55 * 0.55, accuracy: 0.02)
        XCTAssertLessThan(knob.redComponent, 0.8, "旋钮没有透出轨道色")
    }

    func testSegmentsShareWidthEquallyUnlessOneNeedsMore() {
        XCTAssertEqual(UDSegmentLayout.widths(ideal: [56, 56, 56], total: 300), [100, 100, 100])
        XCTAssertEqual(UDSegmentLayout.widths(ideal: [56, 160, 56], total: 300), [70, 160, 70])
        XCTAssertEqual(UDSegmentLayout.widths(ideal: [], total: 300), [])
    }

    func testFillsWidthYieldsToConstraints() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 60))
        let button = UDButtonView("提交", fillsWidth: true)
        button.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            button.topAnchor.constraint(equalTo: container.topAnchor),
        ])
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(button.frame.size, NSSize(width: 320, height: 32))
    }

    // MARK: - 按钮

    func testButtonRunsActionFromClickAccessibilityAndKeyEquivalent() throws {
        var presses = 0
        let button = UDButtonView("保存") { presses += 1 }
        button.keyEquivalent = "\r"
        let window = host(button)
        defer { window.orderOut(nil) }

        button.performClick(nil)
        XCTAssertEqual(presses, 1)
        XCTAssertTrue(button.accessibilityPerformPress())
        XCTAssertEqual(presses, 2)
        XCTAssertTrue(window.performKeyEquivalent(with: try key("\r", code: 36, in: window)))
        XCTAssertEqual(presses, 3)
        XCTAssertEqual(button.accessibilityLabel(), "保存")
        XCTAssertEqual(button.accessibilityRole(), .button)
    }

    /// 进行中的按钮，快捷键和 VoiceOver 都不能再提交一遍，但它仍是可用按钮的样子。
    func testLoadingButtonIgnoresEveryWayOfPressing() throws {
        var presses = 0
        let button = UDButtonView("提交中…", isLoading: true) { presses += 1 }
        button.keyEquivalent = "\r"
        let window = host(button)
        defer { window.orderOut(nil) }

        button.performClick(nil)
        _ = button.accessibilityPerformPress()
        _ = window.performKeyEquivalent(with: try key("\r", code: 36, in: window))
        XCTAssertEqual(presses, 0)
        XCTAssertTrue(button.isEnabled)

        button.isLoading = false
        button.performClick(nil)
        XCTAssertEqual(presses, 1)
    }

    /// VoiceOver 走的是窗口的 AX 树：每个控件恰好一个节点，角色、名字、状态都在上面。
    func testEachControlIsOneNodeInTheAccessibilityTree() throws {
        func nodes(_ root: NSObject) -> [NSObject] {
            let children = (root.value(forKey: "accessibilityChildren") as? [NSObject]) ?? []
            return [root] + children.flatMap(nodes)
        }
        func check(_ view: NSView, role: NSAccessibility.Role, value: Int?) throws {
            let window = host(view)
            defer { window.orderOut(nil) }
            let named = nodes(try XCTUnwrap(window.contentView)).filter {
                ($0.value(forKey: "accessibilityLabel") as? String) == "名字"
            }
            XCTAssertEqual(named.count, 1, "\(type(of: view))")
            XCTAssertEqual(named.first?.value(forKey: "accessibilityRole") as? String, role.rawValue, "\(type(of: view))")
            XCTAssertEqual(named.first?.value(forKey: "accessibilityValue") as? Int, value, "\(type(of: view))")
        }
        try check(UDButtonView("名字"), role: .button, value: nil)
        try check(UDIconButtonView(systemImage: "plus", accessibilityName: "名字"), role: .button, value: nil)
        try check(UDToggleView(isOn: true, accessibilityName: "名字"), role: .checkBox, value: 1)
        try check(UDCheckboxView("名字"), role: .checkBox, value: 0)
        try check(UDTriCheckboxView(state: .part, accessibilityName: "名字"), role: .checkBox, value: 2)
        try check(UDPillToggleView("名字", isOn: true), role: .checkBox, value: 1)
    }

    func testDisabledButtonDoesNothing() {
        var presses = 0
        let button = UDButtonView("保存") { presses += 1 }
        button.isEnabled = false
        button.performClick(nil)
        XCTAssertEqual(presses, 0)
    }

    func testRefreshButtonBlocksPressesWhileSpinningThenFinishesTheTurn() {
        var presses = 0
        let button = UDRefreshButtonView(accessibilityName: "刷新") { presses += 1 }
        let window = host(button)
        defer { window.orderOut(nil) }
        XCTAssertEqual(button.accessibilityLabel(), "刷新")

        button.isRefreshing = true
        button.performClick(nil)
        XCTAssertEqual(presses, 0)
        button.isRefreshing = false
        button.performClick(nil)
        XCTAssertEqual(presses, 1)
        XCTAssertTrue(waitUntil { button.subviews.isEmpty }, "停下后旋转视图没有撤掉")
    }

    func testGlyphButtonHelpIsNameWithoutRepeatingAsHelp() {
        let button = UDGlyphButtonView(icon: .glyph(.tabSql), help: "SQL 编辑器")
        XCTAssertEqual(button.toolTip, "SQL 编辑器")
        XCTAssertEqual(button.accessibilityLabel(), "SQL 编辑器")
        XCTAssertNil(button.accessibilityHelp())
    }

    // MARK: - 两态 / 三态

    func testTwoStateControlsReportOnlyUserChanges() {
        func check(_ control: UDTwoStateButton, _ name: String) {
            var changes: [Bool] = []
            control.onChange = { changes.append($0) }
            control.isOn = true
            XCTAssertEqual(changes, [], "\(name)：代码赋值不该回调")
            XCTAssertEqual(control.accessibilityValue() as? Int, 1, name)
            control.performClick(nil)
            XCTAssertEqual(changes, [false], name)
            XCTAssertFalse(control.isOn, name)
            XCTAssertEqual(control.accessibilityRole(), .checkBox, name)
            control.isEnabled = false
            control.performClick(nil)
            XCTAssertEqual(changes, [false], "\(name)：禁用后仍触发")
        }
        check(UDToggleView(), "开关")
        check(UDCheckboxView("唯一"), "勾选框")
    }

    /// 三态与胶囊由调用方决定下一个状态。
    func testCallerDrivenControlsDoNotFlipThemselves() {
        var presses = 0
        let tri = UDTriCheckboxView(state: .part) { presses += 1 }
        tri.performClick(nil)
        XCTAssertEqual(tri.triState, .part)
        let pill = UDPillToggleView("SELECT", hint: "读取数据") { presses += 1 }
        pill.performClick(nil)
        XCTAssertFalse(pill.isOn)
        XCTAssertEqual(presses, 2)
        XCTAssertEqual(pill.accessibilityHelp(), "读取数据")

        let values = [UDTriState.off, .on, .part].map { UDTriCheckboxView(state: $0).accessibilityValue() as? Int }
        XCTAssertEqual(values, [0, 1, 2])
    }

    // MARK: - 取值控件

    func testSegmentedReportsOnlyUserPicksOfAnotherSegment() throws {
        var picks: [String] = []
        let control = UDSegmentedView(selection: "a", options: [("a", "甲"), ("b", "乙")]) { picks.append($0) }
        control.selection = "b"
        XCTAssertEqual(picks, [])
        let segments = control.subviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(segments.map { $0.accessibilityValue() as? Int }, [0, 1])
        segments[1].performClick(nil)
        XCTAssertEqual(picks, [], "点已选中的那段不该回调")
        segments[0].performClick(nil)
        XCTAssertEqual(picks, ["a"])
        XCTAssertEqual(control.selection, "a")
    }

    func testSegmentedCanCollapseToIconsAndKeepsNames() throws {
        let control = UDSegmentedView(selection: "a", options: [("a", "统一视图"), ("b", "并排视图")], height: 24)
        XCTAssertEqual(control.intrinsicContentSize.height, 24)
        let wide = control.intrinsicContentSize.width
        control.symbol = { $0 == "a" ? "square.split.1x2" : "square.split.2x1" }
        XCTAssertLessThan(control.intrinsicContentSize.width, wide)
        let segments = control.subviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(segments.map { $0.accessibilityLabel() }, ["统一视图", "并排视图"])
        XCTAssertEqual(segments.map(\.toolTip), ["统一视图", "并排视图"])
        XCTAssertEqual(segments.map { $0.accessibilityValue() as? Int }, [1, 0])
    }

    func testPickerButtonLabelDiffersFromMenuButReadsTheChoice() {
        let picker = UDPickerView(selection: 0, options: [(0, "不忽略"), (1, "忽略行尾的空白")], height: 24)
        let plain = picker.intrinsicContentSize.width
        picker.buttonLabel = { $0 == 0 ? "空" : "忽略空白" }
        XCTAssertLessThan(picker.intrinsicContentSize.width, plain)
        XCTAssertEqual(picker.intrinsicContentSize.width, picker.intrinsicContentSize.width.rounded(), "宽度要取整，不然文字被截成省略号")
        XCTAssertEqual(picker.accessibilityValue() as? String, "不忽略")
        picker.selection = 1
        XCTAssertEqual(picker.accessibilityValue() as? String, "忽略行尾的空白")
    }

    func testStepperClampsAndDisablesTheSideAtItsBound() {
        var changes: [Int] = []
        let stepper = UDStepperView(value: 7, in: 0...8, step: 5) { changes.append($0) }
        let halves = stepper.subviews.compactMap { $0 as? NSButton }
        halves[1].performClick(nil)
        XCTAssertEqual(changes, [8])
        XCTAssertFalse(halves[1].isEnabled)
        XCTAssertTrue(halves[0].isEnabled)
        stepper.value = 0
        XCTAssertFalse(halves[0].isEnabled)
        XCTAssertEqual(changes, [8], "代码赋值不该回调")
    }

    func testSliderSnapsClampsAndReportsUserChangesOnly() {
        var changes: [Double] = []
        let slider = UDSliderView(value: 10, in: 8...24, step: 1, accessibilityName: "字号",
                                  valueLabel: { "\(Int($0)) pt" }) { changes.append($0) }
        // 轨道宽 = 384 - 64 = 320，旋钮行程 300。
        slider.frame = NSRect(x: 0, y: 0, width: 384, height: 20)
        XCTAssertEqual(slider.value(at: 10), 8)
        XCTAssertEqual(slider.value(at: 160), 16)
        XCTAssertEqual(slider.value(at: 165), 16, "没有吸附到步长")
        XCTAssertEqual(slider.value(at: 9_999), 24)

        slider.value = 23
        XCTAssertEqual(changes, [])
        XCTAssertTrue(slider.accessibilityPerformIncrement())
        XCTAssertTrue(slider.accessibilityPerformIncrement())
        XCTAssertEqual(changes, [24], "到头之后不该再回调")
        XCTAssertEqual(slider.accessibilityValueDescription(), "24 pt")
        XCTAssertEqual(slider.accessibilityLabel(), "字号")
        slider.isEnabled = false
        XCTAssertFalse(slider.accessibilityPerformDecrement())
    }

    // MARK: - 刷新

    @Observable final class Model { var name = "a"; var other = 0 }

    func testObservationRerunsOnceForReadPropertiesUntilReleased() {
        let model = Model()
        var seen: [String] = []
        var observation: UDObservation? = UDObservation { seen.append(model.name) }
        XCTAssertEqual(seen, ["a"])
        model.name = "b"
        model.name = "c"
        XCTAssertTrue(waitUntil { seen.count > 1 })
        XCTAssertEqual(seen, ["a", "c"], "同一轮里改两次只重跑一次，取最后的值")

        model.other = 1
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(seen.count, 2, "没读过的属性变了不该重跑")

        _ = observation
        observation = nil
        model.name = "d"
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(seen.count, 2, "释放后还在跑")
    }

    /// 切换强调色后，没指定颜色的控件要自己换色。
    func testAccentChangeRedrawsControls() throws {
        let original = AccentState.shared.selected
        defer { AccentState.shared.selected = original }
        AccentState.shared.selected = .blue
        let toggle = UDToggleView(isOn: true)
        let window = host(toggle)
        defer { window.orderOut(nil) }
        toggle.displayIfNeeded()
        XCTAssertTrue(waitUntil { !toggle.needsDisplay })
        let before = try pixel(of: toggle, at: CGPoint(x: 6, y: 12))

        AccentState.shared.selected = .red
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        let after = try pixel(of: toggle, at: CGPoint(x: 6, y: 12))
        XCTAssertGreaterThan(before.blueComponent, before.redComponent)
        XCTAssertGreaterThan(after.redComponent, after.blueComponent)
    }

    /// 深浅外观由控件自己的 `effectiveAppearance` 决定。
    func testControlsFollowAppearance() throws {
        let button = UDButtonView("保存", style: .secondary)
        let window = host(button)
        defer { window.orderOut(nil) }
        func text(_ name: NSAppearance.Name) throws -> CGFloat {
            window.appearance = NSAppearance(named: name)
            let rep = try render(button)
            var total: CGFloat = 0
            for x in 0..<rep.pixelsWide {
                for y in 0..<rep.pixelsHigh {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.5 else { continue }
                    total = max(total, color.brightnessComponent)
                }
            }
            return total
        }
        XCTAssertLessThan(try text(.aqua), 0.5, "浅色下文字应是深色")
        XCTAssertGreaterThan(try text(.darkAqua), 0.9, "深色下文字应是浅色")
    }

    // MARK: - 工具

    private func host(_ view: NSView) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 320, height: 120),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        view.setFrameSize(view.fittingSize)
        window.contentView?.addSubview(view)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        return window
    }

    private func key(_ characters: String, code: UInt16, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func render(_ view: NSView) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private func pixel(of view: NSView, at point: CGPoint) throws -> NSColor {
        let rep = try render(view)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        return try XCTUnwrap(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB))
    }
}
#endif
