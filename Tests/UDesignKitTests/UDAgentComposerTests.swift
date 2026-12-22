#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// `UDAgentComposer`：版式常量 + 两条盯源文本的守卫（同 `UDComposerSourceGuardTests`）；键盘与绑定的行为在 `UDNativeTextTests` 里真按键测。
final class UDAgentComposerTests: XCTestCase {
    /// 工具栏控件与主操作钮都要是点得中的尺寸，且主操作钮不比旁边的控件小。
    func testControlsUseClickableHitTargets() {
        XCTAssertGreaterThanOrEqual(UDAgentComposerLayout.controlHeight, 24)
        XCTAssertGreaterThanOrEqual(UDAgentComposerLayout.primarySize, UDAgentComposerLayout.controlHeight)
    }

    /// 回车要触发发送动作，而不是把焦点留在发送按钮上；且与发送钮同一个门（`canSend`）。
    func testReturnKeyRoutesToSendAction() throws {
        XCTAssertTrue(try source().contains("onSubmit: submitIfAllowed"),
                      "UDAgentComposer 必须把 Return 路由到（受 canSend 约束的）发送动作。")
    }

    /// 发送钮灰着（`canSend == false`：输入为空、不排队的面板正忙）时回车不发。
    func testReturnRespectsCanSend() {
        var sent = 0
        XCTAssertFalse(UDAgentComposerSubmit.perform(canSend: false) { sent += 1 })
        XCTAssertEqual(sent, 0)
        XCTAssertTrue(UDAgentComposerSubmit.perform(canSend: true) { sent += 1 })
        XCTAssertEqual(sent, 1)
    }

    /// 停止必须能从键盘触发，且只在 Agent 在跑时生效。
    func testEscapeRoutesToStopOnlyWhileRunning() throws {
        XCTAssertTrue(try source().contains("onExit: { if canStop { onStop() } }"),
                      "UDAgentComposer 必须让 esc 在 canStop 时触发停止。")
    }

    /// 聚焦时卡片不换强调描边、也不加外环：只留一圈常态 `UD.border`。
    func testFocusDoesNotDrawAccentRing() throws {
        let src = try source()
        XCTAssertTrue(src.contains(".overlay { shape.strokeBorder(UD.border, lineWidth: 1) }"),
                      "UDAgentComposer 的描边应恒为 UD.border。")
        XCTAssertFalse(src.contains("UD.accent.opacity(isFocused"),
                       "UDAgentComposer 聚焦时不应再画外环。")
        XCTAssertFalse(src.contains("isFocused ? UD.accent"),
                       "UDAgentComposer 聚焦时不应换成强调色描边。")
    }

    /// 待发的附件（`attachmentTray`）摆在输入行上面：输入框的左边、宽度、高度都和没有附件时一样，卡片往上长一排。
    /// 放进 `accessory` 的话附件和文字同一行，文字被挤到右边（uTerm 控制台 2026-11-29）。
    @MainActor
    func testAttachmentTraySitsAboveTheInputRow() async throws {
        func frames(tray: Bool) async throws -> (field: NSRect, card: NSRect) {
            let composer = UDAgentComposer(text: .constant(""), placeholder: "Message", canSend: false, onSend: {})
                .attachmentTray(tray ? Color.red.frame(width: 300, height: 60) : nil)
            let host = NSHostingView(rootView: composer.frame(width: 480).fixedSize(horizontal: false, vertical: true))
            host.frame = NSRect(x: 0, y: 0, width: 480, height: host.fittingSize.height)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let field = try XCTUnwrap(host.allDescendants.first { view in
                (view as? NSTextField)?.isEditable == true || (view as? NSTextView)?.isEditable == true
            }, "没找到输入框")
            return (field.convert(field.bounds, to: host), host.bounds)
        }
        let bare = try await frames(tray: false)
        let withTray = try await frames(tray: true)
        XCTAssertEqual(withTray.field.minX, bare.field.minX, accuracy: 0.5)
        XCTAssertEqual(withTray.field.width, bare.field.width, accuracy: 0.5)
        XCTAssertEqual(withTray.field.height, bare.field.height, accuracy: 0.5)
        XCTAssertEqual(withTray.card.height - bare.card.height, 60 + 8 - 4, accuracy: 1,
                       "卡片多出附件那一排（加间距、减去往上收的 4pt）")
    }

    private func source() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // UDesignKitTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // <包根>
            .appendingPathComponent("Sources/UDesignKit/Comms/UDAgentComposer.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }
}

private extension NSView {
    var allDescendants: [NSView] { subviews.flatMap { [$0] + $0.allDescendants } }
}
#endif
