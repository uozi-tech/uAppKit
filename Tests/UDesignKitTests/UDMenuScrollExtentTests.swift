#if canImport(AppKit)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// 限高内滚的 `UDMenu`：表格文档高必须等于各行高之和，滚到底时最后一行贴着视口底边，下面不留空白。
@MainActor
final class UDMenuScrollExtentTests: XCTestCase {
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

    @Observable
    final class PanelModel {
        var isPresented = false
        var tick = 0
    }

    private struct PanelHost: View {
        @Bindable var model: PanelModel
        let rowCount: Int
        let active: Int

        var body: some View {
            VStack(spacing: 0) {
                Color.gray.frame(width: 360, height: 32)
                    .anchoredPanel(isPresented: $model.isPresented) { _ in
                        let _ = model.tick
                        UDMenu(width: 360, items: (0..<rowCount).map { i in
                            UDMenuItem(label: "~/Workspace/uozi/project-\(i)", active: i == active) {}
                        } + [.divider(), UDMenuItem(label: "选择文件夹…", systemImage: "folder.badge.plus") {}])
                    }
                Spacer(minLength: 0)
            }
            .frame(width: 400, height: 60)
        }
    }

    private func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    private func table(in root: NSView) -> UDPanelNativeTableView? {
        if let table = root as? UDPanelNativeTableView { return table }
        for sub in root.subviews { if let found = table(in: sub) { return found } }
        return nil
    }

    private func check(rows: Int, active: Int, roomBelow: CGFloat, line: UInt = #line) throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let model = PanelModel()
        let window = NSWindow(
            contentRect: NSRect(x: screen.visibleFrame.minX + 40,
                                y: screen.visibleFrame.minY + roomBelow + 32 - 60, width: 400, height: 60),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PanelHost(model: model, rowCount: rows, active: active))
        window.alphaValue = 0
        window.orderFrontRegardless()
        windows.append(window)
        pump(0.05)
        model.isPresented = true
        pump(0.12)
        let panel = try XCTUnwrap(window.childWindows?.first)
        for pass in 0..<2 {
            let table = try XCTUnwrap(table(in: XCTUnwrap(panel.contentView)))
            let scroll = try XCTUnwrap(table.enclosingScrollView)
            let clip = scroll.contentView
            let content = table.rect(ofRow: table.numberOfRows - 1).maxY
            let expected = max(content, clip.bounds.height)
            XCTAssertEqual(table.frame.height, expected, accuracy: 0.5, "文档高应等于行高之和", line: line)
            XCTAssertLessThanOrEqual(clip.bounds.maxY, expected + 0.5, "不应滚过最后一行", line: line)
            // 宿主再求值一次（候选刷新）后仍成立。
            model.tick += 1
            pump(0.05)
        }
        model.isPresented = false
        pump(0.05)
    }

    func testDocumentHeightMatchesRows() throws {
        for (rows, active) in [(13, 0), (26, 25), (3, 0)] {
            try check(rows: rows, active: active, roomBelow: 700)
            try check(rows: rows, active: active, roomBelow: 260)
        }
    }
}
#endif
