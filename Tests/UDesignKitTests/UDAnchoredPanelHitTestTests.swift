#if canImport(AppKit)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// 锚定浮层的锚点视图只量位置、按需挂载：未展开时零挂载；展开时对命中测试透明，不吞点击。
@MainActor
final class UDAnchoredPanelHitTestTests: XCTestCase {
    private func anchorViews(in root: NSView, excluding host: NSView) -> [NSView] {
        let isAnchor = root is PassthroughAnchorView || type(of: root) == NSView.self
        return (isAnchor && root !== host ? [root] : []) + root.subviews.flatMap { anchorViews(in: $0, excluding: host) }
    }

    private func waitUntil(_ condition: () -> Bool) -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
        }
        return condition()
    }

    func testClosedAnchoredPanelMountsNoAnchorView() throws {
        _ = NSApplication.shared
        let view = Color.blue
            .frame(width: 300, height: 200)
            .anchoredPanel(isPresented: .constant(false)) { _ in Text("浮层") }
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        defer { window.contentView = NSView(); window.orderOut(nil) }
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()

        XCTAssertTrue(anchorViews(in: content, excluding: content).isEmpty,
                      "未展开的 anchoredPanel 不应常驻挂载 PassthroughAnchorView")
    }

    func testAnchorViewDoesNotSwallowClicks() throws {
        _ = NSApplication.shared
        let view = Color.blue
            .frame(width: 300, height: 200)
            .overlay(alignment: .topLeading) {
                Color.clear
                    .frame(width: 300, height: 200)
                    .allowsHitTesting(false)
                    .anchoredPanel(isPresented: .constant(true)) { _ in Text("浮层").frame(width: 100, height: 40) }
            }
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        defer {
            window.childWindows?.forEach { $0.orderOut(nil); $0.close() }
            window.contentView = NSView()
            window.orderOut(nil)
        }
        let content = try XCTUnwrap(window.contentView)
        XCTAssertTrue(waitUntil {
            content.layoutSubtreeIfNeeded()
            return !self.anchorViews(in: content, excluding: content).isEmpty
        }, "展开时锚点视图应该挂在层级里")

        let anchors = anchorViews(in: content, excluding: content)
        for point in [NSPoint(x: 20, y: 20), NSPoint(x: 150, y: 100), NSPoint(x: 280, y: 180)] {
            let hit = content.hitTest(point)
            XCTAssertFalse(anchors.contains { $0 === hit }, "\(point) 落到了锚点视图上：\(String(describing: hit))")
        }
    }

    /// 懒挂载的锚点从 `false -> true` 展开后，面板位置要对准锚点真实坐标（不因首帧 zero-bounds 偏到窗口原点）。
    func testLazyMountedPanelPositionsAtRealAnchorFrame() throws {
        _ = NSApplication.shared
        final class StateBox: ObservableObject { @Published var open = false }
        struct Host: View {
            @ObservedObject var state: StateBox
            var body: some View {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer().frame(height: 40)
                    HStack(spacing: 0) {
                        Spacer().frame(width: 120)
                        Color.clear
                            .frame(width: 80, height: 28)
                            .anchoredPanel(isPresented: $state.open) { _ in
                                Color.clear.frame(width: 120, height: 50)
                            }
                        Spacer(minLength: 0)
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: 320, height: 240, alignment: .topLeading)
            }
        }

        let state = StateBox()
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 320, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(state: state))
        window.orderFront(nil)
        defer {
            window.childWindows?.forEach { $0.orderOut(nil); $0.close() }
            window.contentView = NSView()
            window.orderOut(nil)
        }
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(anchorViews(in: content, excluding: content).isEmpty, "展开前 0 个锚点视图")

        state.open = true
        XCTAssertTrue(waitUntil { (window.childWindows?.count ?? 0) == 1 }, "懒挂载后未能展开面板")
        let panel = try XCTUnwrap(window.childWindows?.first)
        let anchor = try XCTUnwrap(anchorViews(in: content, excluding: content).first)
        let anchorOnScreen = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        // 面板内容左沿 = panel.frame.minX + 落影留白，应对齐锚点左沿。
        XCTAssertEqual(panel.frame.minX + UDPanelHost.inset, anchorOnScreen.minX, accuracy: 2,
                       "面板横向未对齐锚点真实坐标")

        state.open = false
        XCTAssertTrue(waitUntil {
            (window.childWindows?.isEmpty ?? true) && self.anchorViews(in: content, excluding: content).isEmpty
        }, "关闭后应销毁面板并卸载锚点视图")
    }
}
#endif
