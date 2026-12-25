#if canImport(AppKit)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// `UDMenu` 在浮层里的 ↑ ↓ ↩：高亮怎么走、↩ 触发哪一项，以及 `UDDropdown` 的浮层确实把键交给了菜单。
/// 哪些键会被截下（修饰键、别的窗口、组字中）由 `UDAnchoredPanelEventsTests` 守。
@MainActor
final class UDMenuKeyboardTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        MainActor.assumeIsolated { UDAccessibilityTestSupport.enableAccessibilityTree() }
    }

    // MARK: - 高亮规则

    func testHighlightStartsOnSelectionThenFirstOrLast() {
        let keys = ["a", "b", "c"]
        XCTAssertEqual(UDMenuHighlight.next(.down, in: keys, current: nil, selected: "b"), "b")
        XCTAssertEqual(UDMenuHighlight.next(.up, in: keys, current: nil, selected: "b"), "b")
        XCTAssertEqual(UDMenuHighlight.next(.down, in: keys, current: nil, selected: nil), "a")
        XCTAssertEqual(UDMenuHighlight.next(.up, in: keys, current: nil, selected: nil), "c")
        XCTAssertEqual(UDMenuHighlight.next(.down, in: keys, current: "gone", selected: nil), "a",
                       "高亮项已不在列表里时按没有高亮处理")
        XCTAssertNil(UDMenuHighlight.next(.down, in: [], current: nil, selected: nil))
    }

    func testHighlightMovesAndStopsAtTheEnds() {
        let keys = ["a", "b", "c"]
        XCTAssertEqual(UDMenuHighlight.next(.down, in: keys, current: "a", selected: nil), "b")
        XCTAssertEqual(UDMenuHighlight.next(.down, in: keys, current: "c", selected: nil), "c")
        XCTAssertEqual(UDMenuHighlight.next(.up, in: keys, current: "b", selected: nil), "a")
        XCTAssertEqual(UDMenuHighlight.next(.up, in: keys, current: "a", selected: nil), "a")
    }

    // MARK: - 菜单处理键

    final class Log {
        var picked: [String] = []
        var dismissed = 0
    }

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

    private func host(_ view: some View, size: NSSize = NSSize(width: 260, height: 260)) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.titled], backing: .buffered, defer: false)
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
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
        }
        return condition()
    }

    private func items(_ log: Log, activeB: Bool = false) -> [UDMenuItem] {
        [
            UDMenuItem(label: "标题", systemImage: "info.circle"),          // 纯展示：跳过
            UDMenuItem(label: "A") { log.picked.append("A") },
            .divider(),
            UDMenuItem(label: "B", active: activeB) { log.picked.append("B") },
            UDMenuItem(label: "C") { log.picked.append("C") },
        ]
    }

    private func menu(_ log: Log, router: UDPanelKeyRouter, activeB: Bool = false) -> some View {
        UDMenu(items: items(log, activeB: activeB))
            .environment(\.udPanelKeyRouter, router)
            .environment(\.udMenuDismiss, { log.dismissed += 1 })
    }

    func testArrowsSkipDividersAndDisplayRowsAndReturnPicksTheHighlightedItem() {
        let log = Log()
        let router = UDPanelKeyRouter()
        _ = host(menu(log, router: router))
        XCTAssertTrue(waitUntil { router.hasHandler }, "菜单没有登记键处理")

        XCTAssertFalse(router.handle(.confirm), "没有高亮时 ↩ 不要，交还给窗口")
        XCTAssertTrue(router.handle(.down))   // A（标题是纯展示，跳过）
        XCTAssertTrue(router.handle(.down))   // B（分隔线跳过）
        XCTAssertTrue(router.handle(.confirm))
        XCTAssertEqual(log.picked, ["B"])
        XCTAssertEqual(log.dismissed, 1, "↩ 触发后要收起浮层")
    }

    func testFirstArrowLandsOnTheSelectedItem() {
        let log = Log()
        let router = UDPanelKeyRouter()
        _ = host(menu(log, router: router, activeB: true))
        XCTAssertTrue(waitUntil { router.hasHandler })

        XCTAssertTrue(router.handle(.up))
        XCTAssertTrue(router.handle(.down))
        XCTAssertTrue(router.handle(.confirm))
        XCTAssertEqual(log.picked, ["C"], "第一下落在选中的 B，再 ↓ 是 C")
    }

    func testMenuWithoutActionsLeavesKeysAlone() {
        let router = UDPanelKeyRouter()
        _ = host(UDMenu(items: [UDMenuItem(label: "只读"), .divider()]).environment(\.udPanelKeyRouter, router))
        XCTAssertTrue(waitUntil { router.hasHandler })
        XCTAssertFalse(router.handle(.down))
        XCTAssertFalse(router.handle(.confirm))
    }

    func testMenuUnregistersWhenItLeavesTheTree() {
        let router = UDPanelKeyRouter()
        let window = host(menu(Log(), router: router))
        XCTAssertTrue(waitUntil { router.hasHandler })
        window.contentView = NSView()
        XCTAssertTrue(waitUntil { !router.hasHandler }, "菜单拆掉后处理者还挂着")
    }

    /// 端到端：`UDDropdown` 的浮层给内容注入了通道，里面的 `UDMenu` 登记上去，键走到选项的 action。
    final class RouterProbe {
        var router: UDPanelKeyRouter?
    }

    private struct RouterReader: View {
        let probe: RouterProbe
        @Environment(\.udPanelKeyRouter) private var router
        var body: some View {
            let _ = { probe.router = router }()
            Color.clear.frame(width: 1, height: 1)
        }
    }

    private func nodes(in root: NSObject, depth: Int = 0) -> [NSObject] {
        guard depth < 40 else { return [] }
        let children = (root.value(forKey: "accessibilityChildren") as? [NSObject]) ?? []
        return [root] + children.flatMap { nodes(in: $0, depth: depth + 1) }
    }

    func testDropdownPanelRoutesKeysToItsMenu() throws {
        _ = NSApplication.shared
        NSApp.finishLaunching()
        let log = Log()
        let probe = RouterProbe()
        let window = host(UDDropdown { _ in Text("打开菜单") } content: {
            VStack(spacing: 0) {
                RouterReader(probe: probe)
                UDMenu(items: self.items(log))
            }
        })
        let content = try XCTUnwrap(window.contentView)
        var trigger: NSObject?
        XCTAssertTrue(waitUntil {
            trigger = nodes(in: content).first {
                ($0.value(forKey: "accessibilityRole") as? String) == NSAccessibility.Role.button.rawValue
                    && (($0.value(forKey: "accessibilityLabel") as? String) ?? "").contains("打开菜单")
            }
            return trigger != nil
        })
        XCTAssertTrue((try XCTUnwrap(trigger) as AnyObject).accessibilityPerformPress?() ?? false)
        XCTAssertTrue(waitUntil { !(window.childWindows ?? []).isEmpty }, "浮层没打开")
        XCTAssertTrue(waitUntil { probe.router?.hasHandler ?? false }, "浮层里的菜单没有登记到浮层的通道上")

        let router = try XCTUnwrap(probe.router)
        XCTAssertTrue(router.handle(.down))
        XCTAssertTrue(router.handle(.confirm))
        XCTAssertEqual(log.picked, ["A"])
        XCTAssertTrue(waitUntil { (window.childWindows ?? []).isEmpty }, "↩ 选中后浮层没收起")
    }
}
#endif
