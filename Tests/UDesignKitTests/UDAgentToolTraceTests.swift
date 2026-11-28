#if canImport(AppKit)
import AppKit
import Observation
import SwiftUI
import XCTest
@testable import UDesignKit

/// 工具轨迹「出错默认展开」：调用先以 running 出现、后来才失败时也要展开。
@MainActor
final class UDAgentToolTraceTests: XCTestCase {
    @Observable
    final class Model {
        var status: UDAgentToolTrace.Status = .running
    }

    private struct Host: View {
        @Bindable var model: Model
        var body: some View {
            UDAgentToolTrace(name: "query", arguments: "{\"sql\": \"select 1\"}",
                             result: model.status == .failed ? "permission denied" : nil,
                             status: model.status)
                .frame(width: 320)
        }
    }

    func testAutoExpandRule() {
        XCTAssertTrue(UDAgentToolTrace.shouldAutoExpand(from: .running, to: .failed))
        XCTAssertTrue(UDAgentToolTrace.shouldAutoExpand(from: .pending, to: .failed))
        XCTAssertFalse(UDAgentToolTrace.shouldAutoExpand(from: .running, to: .done))
        XCTAssertFalse(UDAgentToolTrace.shouldAutoExpand(from: .failed, to: .failed))
    }

    func testTraceExpandsWhenRunningCallFails() {
        _ = NSApplication.shared
        let model = Model()
        let hosting = NSHostingView(rootView: Host(model: model))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 320, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        defer { window.contentView = NSView(); window.orderOut(nil) }
        hosting.layoutSubtreeIfNeeded()
        let collapsed = hosting.fittingSize.height

        model.status = .failed
        var expanded = collapsed
        for _ in 0..<80 where expanded < collapsed + 20 {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
            hosting.layoutSubtreeIfNeeded()
            expanded = hosting.fittingSize.height
        }
        XCTAssertGreaterThan(expanded, collapsed + 20, "running → failed 后没有展开（\(collapsed) → \(expanded)）")
    }

    /// 头部的长度标签取调用方传入的 `resultLength`，不再现数 `result.count`；不传时照旧现数。
    final class LengthRecorder {
        var seen: [Int] = []
    }

    private func renderedLengths(resultLength: Int?) -> [Int] {
        _ = NSApplication.shared
        let recorder = LengthRecorder()
        let hosting = NSHostingView(rootView:
            UDAgentToolTrace(name: "query", arguments: "", result: "abc", resultLength: resultLength, status: .done) { n in
                recorder.seen.append(n)
                return "\(n)"
            }
            .frame(width: 320))
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 60)
        hosting.layoutSubtreeIfNeeded()
        return recorder.seen
    }

    func testHeaderUsesCallerSuppliedResultLength() {
        let seen = renderedLengths(resultLength: 48_213)
        XCTAssertFalse(seen.isEmpty, "头部没有渲染长度标签")
        XCTAssertEqual(Set(seen), [48_213])
    }

    func testHeaderCountsResultWhenLengthIsNotSupplied() {
        XCTAssertEqual(Set(renderedLengths(resultLength: nil)), [3])
    }

    func testTruncationUsesSuppliedLengthForTheTotal() {
        let long = String(repeating: "a", count: UDAgentToolTrace.displayCap + 10)
        XCTAssertTrue(UDAgentToolTrace.truncated(long, length: 99_999).contains("99999"))
        XCTAssertEqual(UDAgentToolTrace.truncated("short", length: 5), "short")
    }
}
#endif
