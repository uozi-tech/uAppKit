#if canImport(AppKit)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// 输入框外点击退焦监听按需挂载：未聚焦时零 `MonitorView`，聚焦时挂 1 个，点外部退焦后卸载回 0。
@MainActor
final class UDInputFocusDismissalTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        await MainActor.run {
            for window in windows {
                window.contentView = NSView()
                window.orderOut(nil)
            }
            windows.removeAll()
        }
    }

    private func makeWindow<V: View>(_ rootView: V, size: NSSize = NSSize(width: 360, height: 240)) -> (NSWindow, NSView) {
        _ = NSApplication.shared
        NSApp.finishLaunching()
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        windows.append(window)
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    private func monitorViews(in root: NSView) -> [UDInputFocusDismissMonitor.MonitorView] {
        var result: [UDInputFocusDismissMonitor.MonitorView] = []
        if let m = root as? UDInputFocusDismissMonitor.MonitorView { result.append(m) }
        for sub in root.subviews { result.append(contentsOf: monitorViews(in: sub)) }
        return result
    }

    private func waitUntil(_ condition: () -> Bool) -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
        }
        return condition()
    }

    func testUnfocusedInputsMountZeroMonitorViews() {
        let view = VStack(spacing: 12) {
            UDTextField(placeholder: "field", text: .constant(""))
            UDTextArea(placeholder: "area", text: .constant(""))
            UDSearchField(text: .constant(""))
        }
        .frame(width: 300)
        .padding(16)

        let (_, content) = makeWindow(view)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        content.layoutSubtreeIfNeeded()

        XCTAssertEqual(monitorViews(in: content).count, 0,
                       "未聚焦的 UDTextField / UDTextArea / UDSearchField 不应挂载任何 MonitorView")
    }

    func testFocusedTextFieldMountsOneMonitorAndDismissesOnOutsideClick() throws {
        final class HostState: ObservableObject {
            @Published var text = ""
            @Published var autoFocus = false
        }
        struct Host: View {
            @ObservedObject var state: HostState
            var body: some View {
                VStack(alignment: .leading, spacing: 0) {
                    UDTextField(placeholder: "host", text: $state.text, autoFocus: state.autoFocus)
                        .frame(width: 220)
                        .padding(16)
                    Spacer(minLength: 0)
                }
                .frame(width: 360, height: 240, alignment: .topLeading)
            }
        }

        let state = HostState()
        let (window, content) = makeWindow(Host(state: state))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(monitorViews(in: content).count, 0, "初始未聚焦时 0 个 MonitorView")

        // 聚焦输入框
        window.makeKey()
        state.autoFocus = true
        XCTAssertTrue(waitUntil { self.monitorViews(in: content).count == 1 },
                      "聚焦后应挂载 1 个 MonitorView")

        // 模拟点击输入框外（窗口底部空白处）
        let outsidePoint = NSPoint(x: 320, y: 12)
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: outsidePoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        NSApp.sendEvent(click)

        XCTAssertTrue(waitUntil { self.monitorViews(in: content).isEmpty },
                      "点输入框外部后应退出编辑态并卸载 MonitorView")
    }

    func testFocusedSearchFieldMountsOneMonitorView() {
        final class HostState: ObservableObject {
            @Published var query = ""
            @Published var autoFocus = false
        }
        struct Host: View {
            @ObservedObject var state: HostState
            var body: some View {
                VStack {
                    UDSearchField(text: $state.query, width: 220, autoFocus: state.autoFocus)
                    Spacer()
                }
                .padding(16)
                .frame(width: 320, height: 200)
            }
        }

        let state = HostState()
        let (window, content) = makeWindow(Host(state: state))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(monitorViews(in: content).count, 0)

        window.makeKey()
        state.autoFocus = true
        XCTAssertTrue(waitUntil { self.monitorViews(in: content).count == 1 },
                      "UDSearchField 聚焦后应挂载 1 个 MonitorView")

        state.autoFocus = false
        XCTAssertTrue(waitUntil { self.monitorViews(in: content).isEmpty },
                      "UDSearchField 失焦后应卸载 MonitorView")
    }
}
#endif
