#if canImport(AppKit)
import AppKit
import Observation
import SwiftUI
import XCTest
@testable import UDesignKit

/// `UDMenu` 与 `UDModelPicker` 原生 `NSTableView` 优化的回归测试：
/// - 悬停与 ↑↓ 键盘导航零 SwiftUI `body` 失效、零 `reloadData()`、零重复过滤；
/// - 整表仅 1 个 `NSTrackingArea`，大列表（2000 行）仅实例化可视区 cell（真复用）；
/// - `UDModelPicker` 过滤记忆化、键盘导航、搜索收缩同拍定高、受限浮层不闪缩；
/// - 辅助功能（VoiceOver 角色、选中态、help 去重、`accessibilityPerformPress`）与深浅外观重绘。
@MainActor
final class UDMenuAndModelPickerOptimizationTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        await MainActor.run {
            for window in windows {
                for child in window.childWindows ?? [] { child.orderOut(nil) }
                window.contentView = NSView()
                window.orderOut(nil)
            }
            windows.removeAll()
        }
    }

    // MARK: - Helpers

    private func host(_ view: some View, size: NSSize = NSSize(width: 340, height: 420)) -> NSWindow {
        _ = NSApplication.shared
        NSApp.finishLaunching()
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .topLeading))
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        windows.append(window)
        return window
    }

    private func waitUntil(_ condition: () -> Bool) -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        return condition()
    }

    private func descendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var result: [T] = []
        if let typed = root as? T { result.append(typed) }
        for sub in root.subviews {
            result.append(contentsOf: descendants(of: type, in: sub))
        }
        return result
    }

    private func largeModelGroups(providerCount: Int = 10, modelsPerProvider: Int = 200) -> [UDModelPickerGroup] {
        (0..<providerCount).map { p in
            let pid = "provider-\(p)"
            let items = (0..<modelsPerProvider).map { m in
                UDModelPickerItem(
                    id: "\(pid)/model-\(m)",
                    groupID: pid,
                    title: "model-\(p)-\(m)",
                    detail: m == 0 ? "推荐" : nil
                )
            }
            return UDModelPickerGroup(id: pid, title: "Provider \(p)", items: items)
        }
    }

    // MARK: - UDMenu: 悬停隔离、键盘隔离、单追踪区与大列表 cell 复用

    private final class EvalCounter {
        var count = 0
    }

    private struct CountingUDMenuHost: View {
        let items: [UDMenuItem]
        let router: UDPanelKeyRouter
        let counter: EvalCounter
        let onDismiss: () -> Void

        var body: some View {
            let _ = { counter.count += 1 }()
            UDMenu(width: 240, head: "模型列表", maxHeight: 300, items: items)
                .environment(\.udPanelKeyRouter, router)
                .environment(\.udMenuDismiss, onDismiss)
        }
    }

    func testUDMenuHoverAndKeyboardDoNotInvalidateBodyOrReloadTable() throws {
        let router = UDPanelKeyRouter()
        let counter = EvalCounter()
        var picked: [String] = []
        var dismissed = 0
        let items = (0..<1_000).map { i in
            UDMenuItem(label: "Item \(i)", active: i == 5) { picked.append("Item \(i)") }
        }

        let window = host(CountingUDMenuHost(items: items, router: router, counter: counter) { dismissed += 1 })
        let content = try XCTUnwrap(window.contentView)

        var table: UDPanelNativeTableView?
        XCTAssertTrue(waitUntil {
            table = self.descendants(of: UDPanelNativeTableView.self, in: content).first
            return table != nil && router.hasHandler && (table?.numberOfRows ?? 0) == 1_000
        })
        let nativeTable = try XCTUnwrap(table)
        nativeTable.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        // 验证 1：单追踪区（不随 1000 行膨胀）
        XCTAssertEqual(nativeTable.trackingAreas.count, 1, "UDMenu 整表只能挂 1 个 NSTrackingArea")

        // 验证 2：真虚拟化 / cell 复用（1000 行只实例化可视区附近少量 cell）
        let instantiatedCells = descendants(of: UDMenuNativeCellView.self, in: nativeTable)
        XCTAssertGreaterThan(instantiatedCells.count, 0)
        XCTAssertLessThan(instantiatedCells.count, 40,
                          "1000 行菜单不应实例化全部行：当前 \(instantiatedCells.count)")

        let bodyBefore = counter.count
        let reloadsBefore = nativeTable.reloadCountForTesting

        // 验证 3：跨行悬停 50 次不触发 SwiftUI body 重算、不触发 reloadData
        for row in 0..<50 {
            nativeTable.dispatchHoverRow(row % 12)
        }
        nativeTable.dispatchHoverRow(-1)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(counter.count, bodyBefore, "悬停不应使 UDMenu 宿主 body 失效")
        XCTAssertEqual(nativeTable.reloadCountForTesting, reloadsBefore, "悬停不应触发 NSTableView.reloadData")

        // 验证 4：键盘 ↑ ↓ 移动高亮同样零 body 失效、零 reloadData，并能正确 ↩ 确认
        XCTAssertTrue(router.handle(.down)) // 落在选中项 Item 5
        XCTAssertTrue(router.handle(.down)) // Item 6
        XCTAssertTrue(router.handle(.down)) // Item 7
        XCTAssertTrue(router.handle(.up))   // Item 6
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(counter.count, bodyBefore, "↑ ↓ 导航不应使 UDMenu 宿主 body 失效")
        XCTAssertEqual(nativeTable.reloadCountForTesting, reloadsBefore, "↑ ↓ 导航不应触发 reloadData")

        XCTAssertTrue(router.handle(.confirm))
        XCTAssertEqual(picked, ["Item 6"])
        XCTAssertEqual(dismissed, 1)
    }

    func testUDMenuHoverToKeyboardHandoffAndDividerClear() throws {
        let router = UDPanelKeyRouter()
        var picked: [String] = []
        let items: [UDMenuItem] = [
            UDMenuItem(label: "A") { picked.append("A") },
            .divider(),
            UDMenuItem(label: "B") { picked.append("B") },
            UDMenuItem(label: "C") { picked.append("C") },
        ]
        let window = host(UDMenu(items: items).environment(\.udPanelKeyRouter, router))
        let content = try XCTUnwrap(window.contentView)

        var table: UDPanelNativeTableView?
        XCTAssertTrue(waitUntil {
            table = self.descendants(of: UDPanelNativeTableView.self, in: content).first
            return table != nil && router.hasHandler
        })
        let nativeTable = try XCTUnwrap(table)

        // 鼠标悬停到 B（row 2），再按 ↓ 应无缝落到 C
        nativeTable.dispatchHoverRow(2)
        XCTAssertTrue(router.handle(.down))
        XCTAssertTrue(router.handle(.confirm))
        XCTAssertEqual(picked, ["C"])

        // 鼠标移到分隔线（row 1）应清掉高亮，↩ 返回 false
        nativeTable.dispatchHoverRow(1)
        XCTAssertFalse(router.handle(.confirm))
    }

    func testUDMenuAccessibilityAndPerformPress() throws {
        var picked: [String] = []
        var dismissed = 0
        let items: [UDMenuItem] = [
            UDMenuItem(label: "纯展示"),
            UDMenuItem(label: "选项甲", active: true) { picked.append("甲") },
            .divider(),
            UDMenuItem(label: "开关乙", checked: true) { picked.append("乙") },
        ]
        let window = host(UDMenu(items: items).environment(\.udMenuDismiss, { dismissed += 1 }))
        let content = try XCTUnwrap(window.contentView)

        var cells: [UDMenuNativeCellView] = []
        XCTAssertTrue(waitUntil {
            cells = self.descendants(of: UDMenuNativeCellView.self, in: content)
            return cells.count == 4
        })

        let byLabel = Dictionary(uniqueKeysWithValues: cells.compactMap { cell -> (String, UDMenuNativeCellView)? in
            guard let label = cell.accessibilityLabel(), !label.isEmpty else { return nil }
            return (label, cell)
        })

        let displayCell = try XCTUnwrap(byLabel["纯展示"])
        XCTAssertEqual(displayCell.accessibilityRole(), .staticText)
        XCTAssertFalse(displayCell.accessibilityPerformPress())

        let activeCell = try XCTUnwrap(byLabel["选项甲"])
        XCTAssertEqual(activeCell.accessibilityRole(), .button)
        XCTAssertTrue(activeCell.isAccessibilitySelected())

        let checkedCell = try XCTUnwrap(byLabel["开关乙"])
        XCTAssertEqual(checkedCell.accessibilityRole(), .button)
        XCTAssertTrue(checkedCell.isAccessibilitySelected())
        XCTAssertTrue(checkedCell.accessibilityPerformPress())
        XCTAssertEqual(picked, ["乙"])
        XCTAssertEqual(dismissed, 1)

        // 分隔线不暴露为辅助功能元素
        let nonElements = cells.filter { !$0.isAccessibilityElement() }
        XCTAssertEqual(nonElements.count, 1)
    }

    // MARK: - UDModelPicker: 过滤记忆化、大列表虚拟化、悬停/键盘零重算

    func testModelPickerControllerMemoizesFilteringAcrossUnchangedInputs() {
        let controller = UDModelPickerController()
        let groups = largeModelGroups(providerCount: 10, modelsPerProvider: 200)

        let first = controller.snapshot(groups: groups, query: "")
        XCTAssertEqual(controller.filterRunCount, 1)
        XCTAssertEqual(first.navigableItems.count, 2_000)
        XCTAssertEqual(first.rows.count, 2_010) // 10 个分组头 + 2000 项

        // 相同 (groups, query) 再次求快照：直接命中缓存，不重跑过滤
        let second = controller.snapshot(groups: groups, query: "")
        XCTAssertTrue(first === second)
        XCTAssertEqual(controller.filterRunCount, 1)

        // 变更 query：仅重跑 1 次过滤
        let filtered = controller.snapshot(groups: groups, query: "model-3-199")
        XCTAssertEqual(controller.filterRunCount, 2)
        XCTAssertEqual(filtered.navigableItems.map(\.id), ["provider-3/model-199"])
        XCTAssertEqual(filtered.rows.count, 2) // 1 组头 + 1 项

        // 再次命中缓存
        let filteredAgain = controller.snapshot(groups: groups, query: "model-3-199")
        XCTAssertTrue(filtered === filteredAgain)
        XCTAssertEqual(controller.filterRunCount, 2)
    }

    private struct CountingUDModelPickerHost: View {
        let groups: [UDModelPickerGroup]
        let selection: String?
        let counter: EvalCounter
        let onSelect: (UDModelPickerItem) -> Void
        let onDismiss: () -> Void

        var body: some View {
            let _ = { counter.count += 1 }()
            UDModelPicker(
                groups: groups,
                selection: selection,
                actions: [UDModelPickerAction(title: "管理模型…", systemImage: "slider.horizontal.3") {}],
                onSelect: onSelect
            )
            .environment(\.udMenuDismiss, onDismiss)
        }
    }

    func testUDModelPickerLargeListVirtualizationHoverAndKeyboard() throws {
        let groups = largeModelGroups(providerCount: 10, modelsPerProvider: 200)
        let counter = EvalCounter()
        var selectedItems: [UDModelPickerItem] = []
        var dismissed = 0

        let picker = CountingUDModelPickerHost(
            groups: groups,
            selection: "provider-0/model-2",
            counter: counter,
            onSelect: { selectedItems.append($0) },
            onDismiss: { dismissed += 1 }
        )

        let window = host(picker, size: NSSize(width: 320, height: 460))
        let content = try XCTUnwrap(window.contentView)

        var table: UDPanelNativeTableView?
        var monitorView: UDModelPickerKeyMonitor.MonitorView?
        XCTAssertTrue(waitUntil {
            table = self.descendants(of: UDPanelNativeTableView.self, in: content).first
            monitorView = self.descendants(of: UDModelPickerKeyMonitor.MonitorView.self, in: content).first
            return table != nil && monitorView != nil && (table?.numberOfRows ?? 0) == 2_010
        })
        let nativeTable = try XCTUnwrap(table)
        let keyMonitor = try XCTUnwrap(monitorView)
        nativeTable.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        // 验证 1：单追踪区 + 真 cell 复用（2010 行仅创建少量 cell）
        XCTAssertEqual(nativeTable.trackingAreas.count, 1)
        let cells = descendants(of: UDModelPickerNativeCellView.self, in: nativeTable)
        XCTAssertGreaterThan(cells.count, 0)
        XCTAssertLessThan(cells.count, 40, "2010 行模型列表不应实例化全部行：当前 \(cells.count)")

        let bodyBefore = counter.count
        let reloadsBefore = nativeTable.reloadCountForTesting

        // 验证 2：悬停在多个模型行上，零 body 失效、零 reloadData；移出表区保留高亮（方便回车确认）
        nativeTable.dispatchHoverRow(1) // provider-0/model-0
        nativeTable.dispatchHoverRow(2) // provider-0/model-1
        nativeTable.dispatchHoverRow(-1)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(counter.count, bodyBefore, "悬停不应使 UDModelPicker 宿主 body 失效")
        XCTAssertEqual(nativeTable.reloadCountForTesting, reloadsBefore)

        // 验证 3：键盘 ↓ 移动到 provider-0/model-2，再 ↩ 选中并收起，零 body 失效、零 reloadData
        XCTAssertEqual(keyMonitor.onKey?(.down), true)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(counter.count, bodyBefore, "↑ ↓ 导航不应使 UDModelPicker 宿主 body 失效")
        XCTAssertEqual(nativeTable.reloadCountForTesting, reloadsBefore)
        XCTAssertEqual(keyMonitor.onKey?(.enter), true)
        XCTAssertEqual(selectedItems.map(\.id), ["provider-0/model-2"])
        XCTAssertEqual(dismissed, 1)
    }

    func testUDModelPickerAccessibilityMatchesUDHelpSemantics() throws {
        var picked: [UDModelPickerItem] = []
        let groups = [
            UDModelPickerGroup(id: "a", title: "Anthropic", items: [
                UDModelPickerItem(id: "a/1", groupID: "a", title: "claude-opus"),
                UDModelPickerItem(id: "a/2", groupID: "a", title: "claude-old", detail: "不在列表中"),
            ]),
        ]
        let window = host(UDModelPicker(groups: groups, selection: "a/1") { picked.append($0) })
        let content = try XCTUnwrap(window.contentView)

        var cells: [UDModelPickerNativeCellView] = []
        XCTAssertTrue(waitUntil {
            cells = self.descendants(of: UDModelPickerNativeCellView.self, in: content)
            return cells.count == 3
        })

        // 组头
        let header = cells[0]
        XCTAssertEqual(header.accessibilityRole(), .staticText)
        XCTAssertEqual(header.accessibilityLabel(), "Anthropic")

        // 无 detail 的选中项：AXLabel == title，AXHelp 清空避免 VoiceOver 念两遍
        let first = cells[1]
        XCTAssertEqual(first.accessibilityRole(), .button)
        XCTAssertEqual(first.accessibilityLabel(), "claude-opus")
        XCTAssertEqual(first.accessibilityHelp(), "")
        XCTAssertTrue(first.isAccessibilitySelected())
        XCTAssertEqual(first.toolTip, "claude-opus")

        // 带 detail 的未选项：AXLabel 包含 detail，AXHelp 保留完整模型名
        let second = cells[2]
        XCTAssertEqual(second.accessibilityRole(), .button)
        XCTAssertEqual(second.accessibilityLabel(), "claude-old, 不在列表中")
        XCTAssertEqual(second.accessibilityHelp(), "claude-old")
        XCTAssertFalse(second.isAccessibilitySelected())
        XCTAssertTrue(second.accessibilityPerformPress())
        XCTAssertEqual(picked.map(\.id), ["a/2"])
    }

    // MARK: - 定高与受限浮层单拍不闪缩

    @Observable
    final class PickerPanelModel {
        var isPresented = false
        var groups: [UDModelPickerGroup] = []
    }

    private struct PickerPanelHost: View {
        @Bindable var model: PickerPanelModel
        var body: some View {
            VStack(spacing: 0) {
                Color.gray.frame(width: 120, height: 24)
                    .anchoredPanel(isPresented: $model.isPresented, becomesKey: true) { _ in
                        UDModelPicker(
                            groups: model.groups,
                            selection: "provider-0/model-15",
                            actions: [UDModelPickerAction(title: "管理模型…", systemImage: "slider.horizontal.3") {}],
                            onSelect: { _ in }
                        )
                    }
                Spacer(minLength: 0)
            }
            .frame(width: 400, height: 60)
        }
    }

    func testConstrainedUDModelPickerOpensAtFinalHeightWithoutResizeFlash() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let model = PickerPanelModel()
        model.groups = largeModelGroups(providerCount: 5, modelsPerProvider: 20)

        let hostView = NSHostingView(rootView: PickerPanelHost(model: model))
        hostView.frame = NSRect(x: 0, y: 0, width: 400, height: 60)
        let roomBelow: CGFloat = 260
        let window = NSWindow(
            contentRect: NSRect(
                x: screen.visibleFrame.minX + 40,
                y: screen.visibleFrame.minY + roomBelow + 24 - 60,
                width: 400,
                height: 60
            ),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostView
        window.alphaValue = 0
        window.orderFrontRegardless()
        windows.append(window)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        var resizes: [CGFloat] = []
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: nil,
            queue: nil
        ) { note in
            guard let panel = note.object as? NSPanel else { return }
            MainActor.assumeIsolated { resizes.append(panel.frame.height) }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        model.isPresented = true
        var panel: NSPanel?
        for _ in 0..<40 where panel == nil {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            panel = window.childWindows?.compactMap { $0 as? NSPanel }.first
        }
        let presented = try XCTUnwrap(panel, "UDModelPicker 浮层没有呈现")
        let initialHeight = presented.frame.height
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        model.isPresented = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        XCTAssertEqual(resizes, [], "受限 UDModelPicker 呈现后不应再改尺寸（避免打开闪缩）：初始 \(initialHeight)")
        XCTAssertLessThanOrEqual(initialHeight - UDPanelHost.inset * 2, roomBelow, "受限 UDModelPicker 应压进可用高度内：初始 \(initialHeight)")
    }

    func testUDModelPickerSizingHugsShortListAndCapsLongList() {
        let shortGroups = [
            UDModelPickerGroup(id: "a", title: "Anthropic", items: [
                UDModelPickerItem(id: "a/1", groupID: "a", title: "claude-opus"),
                UDModelPickerItem(id: "a/2", groupID: "a", title: "claude-haiku"),
            ]),
        ]
        let longGroups = largeModelGroups(providerCount: 5, modelsPerProvider: 100)

        let shortHost = NSHostingView(rootView: UDModelPicker(groups: shortGroups, selection: nil) { _ in })
        let longHost = NSHostingView(rootView: UDModelPicker(groups: longGroups, selection: nil) { _ in })

        let shortH = shortHost.fittingSize.height
        let longH = longHost.fittingSize.height

        XCTAssertLessThan(shortH, 160, "短列表应贴合内容高，不应撑到上限：\(shortH)")
        XCTAssertGreaterThan(longH, UDModelPicker.listMaxHeight, "长列表总高应包含搜索框 + 列表上限")
        XCTAssertLessThan(longH, UDModelPicker.listMaxHeight + 80, "长列表应受 listMaxHeight 封顶：\(longH)")
    }

    func testCellsRenderCleanlyInDarkAndLightAppearance() throws {
        let menuCell = UDMenuNativeCellView(frame: NSRect(x: 0, y: 0, width: 220, height: UDMenuLayout.singleLineItemHeight))
        menuCell.configure(
            visual: UDMenuRowVisual(UDMenuItem(label: "复制路径", systemImage: "doc.on.doc", kbd: "⌘C", active: true) {}),
            highlighted: true
        )

        let pickerCell = UDModelPickerNativeCellView(frame: NSRect(x: 0, y: 0, width: 280, height: UDModelPickerLayout.itemRowHeight))
        pickerCell.configure(
            row: .item(UDModelPickerItem(id: "a/1", groupID: "a", title: "claude-opus-4-7", detail: "不在列表中")),
            selected: true,
            highlighted: false
        )

        for name in [NSAppearance.Name.darkAqua, .aqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for cell in [menuCell as NSView, pickerCell as NSView] {
                cell.appearance = appearance
                guard let rep = cell.bitmapImageRepForCachingDisplay(in: cell.bounds) else {
                    XCTFail("无法生成离屏位图")
                    return
                }
                cell.cacheDisplay(in: cell.bounds, to: rep)
                XCTAssertGreaterThan(rep.pixelsWide, 0)
                XCTAssertGreaterThan(rep.pixelsHigh, 0)
            }
        }
    }
}
#endif
