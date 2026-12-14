import SwiftUI
import XCTest
@testable import UDesignKit
#if os(macOS)
import AppKit
#endif

/// 渲染窗口与贴底策略（由 uTerm `AgentMessageWindowTests` / `AgentStreamingPolicyTests` 移植）。
/// 钉的是「只裁渲染、不裁数据」的窗口算术，以及「听可滚高度、按窗口合并」的贴底规则。
@MainActor
final class UDAgentTranscriptPolicyTests: XCTestCase {
    // MARK: - 窗口算术

    func testWindowKeepsTheTailAndNeverDropsBelowZero() {
        XCTAssertEqual(UDTranscriptWindow.startIndex(count: 1000, limit: 200), 800)
        XCTAssertEqual(UDTranscriptWindow.hiddenCount(count: 1000, limit: 200), 800)
        XCTAssertEqual(UDTranscriptWindow.startIndex(count: 200, limit: 200), 0)
        XCTAssertEqual(UDTranscriptWindow.startIndex(count: 10, limit: 200), 0)
        XCTAssertEqual(UDTranscriptWindow.startIndex(count: 1000, limit: Int.max), 0)
        XCTAssertEqual(UDTranscriptWindow.startIndex(count: 1000, limit: 0), 0)
        XCTAssertEqual(UDTranscriptWindow.startIndex(count: 0, limit: 200), 0)
        XCTAssertEqual(UDTranscriptWindow.hiddenCount(count: 200, limit: 200), 0)
    }

    func testWindowExpansionSaturatesInsteadOfOverflowing() {
        XCTAssertEqual(UDTranscriptWindow.expanded(200, count: 1000), 400)
        XCTAssertEqual(UDTranscriptWindow.expanded(200, count: 300), 300, "剩下不足一步就直接放开全部")
        XCTAssertEqual(UDTranscriptWindow.expanded(1000, count: 1000), 1000)
        XCTAssertEqual(UDTranscriptWindow.expanded(Int.max, count: 1000), 1000)
        XCTAssertEqual(UDTranscriptWindow.expanded(Int.max - 1, count: Int.max), Int.max)
    }

    // MARK: - 贴底

    func testNearBottomAllowsShortContentAndToleranceBand() {
        XCTAssertTrue(UDTranscriptScrollPolicy.isNearBottom(visibleMaxY: 400, contentHeight: 300))
        XCTAssertTrue(UDTranscriptScrollPolicy.isNearBottom(visibleMaxY: 910, contentHeight: 1_000))
        XCTAssertFalse(UDTranscriptScrollPolicy.isNearBottom(visibleMaxY: 800, contentHeight: 1_000))
        XCTAssertFalse(UDTranscriptScrollPolicy.isNearBottom(visibleMaxY: .nan, contentHeight: 1_000))
        XCTAssertFalse(UDTranscriptScrollPolicy.isNearBottom(visibleMaxY: 1_000, contentHeight: .infinity))
    }

    private typealias Tail = UDTranscriptScrollPolicy.TailGeometry

    func testTailGeometryMeasuresContentBeyondViewport() {
        let pinned = Tail(contentHeight: 1_000, containerHeight: 600, visibleMaxY: 1_000)
        XCTAssertEqual(pinned.scrollableHeight, 400)
        XCTAssertTrue(pinned.isNearBottom)
        XCTAssertEqual(Tail(contentHeight: 300, containerHeight: 600, visibleMaxY: 600).scrollableHeight, 0)
        XCTAssertEqual(Tail(contentHeight: .nan, containerHeight: 600, visibleMaxY: 600).scrollableHeight, 0)
    }

    func testRepinWhenPinnedContentGrowsOrViewportShrinks() {
        let before = Tail(contentHeight: 1_000, containerHeight: 600, visibleMaxY: 1_000)
        XCTAssertTrue(UDTranscriptScrollPolicy.needsRepin(
            from: before, to: Tail(contentHeight: 1_120, containerHeight: 600, visibleMaxY: 1_000)),
            "流式 Markdown 重排把内容撑高")
        XCTAssertTrue(UDTranscriptScrollPolicy.needsRepin(
            from: before, to: Tail(contentHeight: 1_000, containerHeight: 560, visibleMaxY: 960)),
            "排队条带把视口挤矮")
    }

    func testNoRepinAwayFromBottomOrWhenHeightHolds() {
        let away = Tail(contentHeight: 3_000, containerHeight: 600, visibleMaxY: 1_400)
        XCTAssertFalse(UDTranscriptScrollPolicy.needsRepin(
            from: away, to: Tail(contentHeight: 3_400, containerHeight: 600, visibleMaxY: 1_400)))
        let pinned = Tail(contentHeight: 1_000, containerHeight: 600, visibleMaxY: 1_000)
        XCTAssertFalse(UDTranscriptScrollPolicy.needsRepin(
            from: pinned, to: Tail(contentHeight: 1_000.3, containerHeight: 600, visibleMaxY: 1_000)))
        XCTAssertFalse(UDTranscriptScrollPolicy.needsRepin(
            from: pinned, to: Tail(contentHeight: 900, containerHeight: 600, visibleMaxY: 900)))
    }

    // MARK: - 合并器

    func testCoalescerFiresOncePerWindow() async throws {
        let coalescer = UDTailScrollCoalescer(delay: 0.02)
        var fired = 0
        coalescer.schedule { fired += 1 }
        coalescer.schedule { fired += 100 }
        XCTAssertTrue(coalescer.isPending)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(fired, 1)
        XCTAssertFalse(coalescer.isPending)
        coalescer.schedule { fired += 1 }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(fired, 2)
    }

    func testCoalescerRestartDebouncesAndCancelDrops() async throws {
        let coalescer = UDTailScrollCoalescer(delay: 0.03)
        var log: [String] = []
        coalescer.restart { log.append("first") }
        coalescer.restart { log.append("second") }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(log, ["second"])
        coalescer.schedule { log.append("dropped") }
        coalescer.cancel()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(log, ["second"])
    }

    func testToolTraceTruncatesDisplayOnly() {
        let long = String(repeating: "a", count: 5_000)
        let shown = UDAgentToolTrace.truncated(long)
        XCTAssertTrue(shown.hasPrefix(String(repeating: "a", count: UDAgentToolTrace.displayCap)))
        XCTAssertTrue(shown.contains("全文 5000 字符"))
        XCTAssertEqual(UDAgentToolTrace.truncated("short"), "short")
    }

    // MARK: - 原生滚动坐标换算

    func testMacOSNativeScrollMathHandlesFlippedAndUnflippedCoordinates() {
        // Flipped (y = 0 at top, y = docHeight at bottom)
        let flippedBottom = UDTranscriptNativeScrollMath.macOSSnapshot(
            documentHeight: 1_200,
            visibleRect: CGRect(x: 0, y: 600, width: 400, height: 600),
            topInset: 0, bottomInset: 0, isFlipped: true, clipOriginY: 600)
        XCTAssertEqual(flippedBottom.contentHeight, 1_200)
        XCTAssertEqual(flippedBottom.containerHeight, 600)
        XCTAssertEqual(flippedBottom.visibleMaxY, 1_200)
        XCTAssertTrue(flippedBottom.tailGeometry.isNearBottom)
        XCTAssertEqual(
            UDTranscriptNativeScrollMath.macOSTargetBottomOriginY(
                documentHeight: 1_200, clipHeight: 600, topInset: 10, bottomInset: 20, isFlipped: true),
            620)
        // Short flipped document clamps to -topInset
        XCTAssertEqual(
            UDTranscriptNativeScrollMath.macOSTargetBottomOriginY(
                documentHeight: 200, clipHeight: 600, topInset: 12, bottomInset: 0, isFlipped: true),
            -12)

        // Unflipped (y = 0 at bottom, y = docHeight at top)
        let unflippedBottom = UDTranscriptNativeScrollMath.macOSSnapshot(
            documentHeight: 1_200,
            visibleRect: CGRect(x: 0, y: 0, width: 400, height: 600),
            topInset: 0, bottomInset: 0, isFlipped: false, clipOriginY: 0)
        XCTAssertEqual(unflippedBottom.visibleMaxY, 1_200)
        XCTAssertTrue(unflippedBottom.tailGeometry.isNearBottom)

        let unflippedAway = UDTranscriptNativeScrollMath.macOSSnapshot(
            documentHeight: 1_200,
            visibleRect: CGRect(x: 0, y: 300, width: 400, height: 600),
            topInset: 0, bottomInset: 0, isFlipped: false, clipOriginY: 300)
        XCTAssertEqual(unflippedAway.visibleMaxY, 900)
        XCTAssertFalse(unflippedAway.tailGeometry.isNearBottom)

        XCTAssertEqual(
            UDTranscriptNativeScrollMath.macOSTargetBottomOriginY(
                documentHeight: 1_200, clipHeight: 600, topInset: 10, bottomInset: 20, isFlipped: false),
            -20)
    }

    func testIOSNativeScrollMathClampsShortAndTallContent() {
        XCTAssertEqual(
            UDTranscriptNativeScrollMath.iOSTargetBottomOffsetY(
                contentHeight: 1_500, containerHeight: 600, topInset: 44, bottomInset: 34),
            934)
        XCTAssertEqual(
            UDTranscriptNativeScrollMath.iOSTargetBottomOffsetY(
                contentHeight: 200, containerHeight: 600, topInset: 44, bottomInset: 34),
            -44)
    }

    // MARK: - 原生贴底状态机

    func testScrollControllerCoalescesRepinAndIgnoresUnmovedTrailingBoundsChange() async throws {
        let controller = UDTranscriptScrollController(delay: 0.02)
        var pinCount = 0
        var latest = UDTranscriptScrollSnapshot(contentHeight: 1_000, containerHeight: 600, visibleMaxY: 1_000, clipOriginY: 400)
        controller.scrollToBottomAction = {
            pinCount += 1
            latest = UDTranscriptScrollSnapshot(
                contentHeight: latest.contentHeight, containerHeight: latest.containerHeight,
                visibleMaxY: latest.contentHeight, clipOriginY: latest.contentHeight - latest.containerHeight)
            return true
        }
        controller.currentSnapshotProvider = { latest }
        controller.handleAttached(snapshot: latest)

        // 流式增高 200pt（超出 96pt 容差）→ 触发合并贴底
        latest = UDTranscriptScrollSnapshot(contentHeight: 1_200, containerHeight: 600, visibleMaxY: 1_000, clipOriginY: 400)
        controller.handleGeometryDidChange(snapshot: latest)
        XCTAssertTrue(controller.isRepinPending)
        XCTAssertTrue(controller.followsTail)

        // 伴随发出的同 clipOriginY boundsDidChange 不应误判为用户滚动而取消贴底
        controller.handleBoundsDidChange(snapshot: latest)
        XCTAssertTrue(controller.followsTail)
        XCTAssertTrue(controller.isRepinPending)

        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(pinCount, 1)
        XCTAssertTrue(controller.followsTail)
    }

    func testScrollControllerDisengagesOnUserScrollAndReengagesAtBottom() async throws {
        let controller = UDTranscriptScrollController(delay: 0.02)
        var pinCount = 0
        controller.scrollToBottomAction = { pinCount += 1; return true }
        let atBottom = UDTranscriptScrollSnapshot(contentHeight: 1_200, containerHeight: 600, visibleMaxY: 1_200, clipOriginY: 600)
        controller.handleAttached(snapshot: atBottom)

        // 内容增高触发待贴底，但用户立即开始 live scroll → 立刻取消并不贴底
        controller.handleGeometryDidChange(snapshot: UDTranscriptScrollSnapshot(
            contentHeight: 1_400, containerHeight: 600, visibleMaxY: 1_200, clipOriginY: 600))
        XCTAssertTrue(controller.isRepinPending)
        controller.handleWillStartLiveScroll()
        XCTAssertFalse(controller.followsTail)
        XCTAssertFalse(controller.isRepinPending)

        // 停在中段 → 保持不跟随；后续再增高也不拽回底部
        let middle = UDTranscriptScrollSnapshot(contentHeight: 1_400, containerHeight: 600, visibleMaxY: 800, clipOriginY: 200)
        controller.handleDidEndLiveScroll(snapshot: middle)
        XCTAssertFalse(controller.followsTail)
        controller.handleGeometryDidChange(snapshot: UDTranscriptScrollSnapshot(
            contentHeight: 1_600, containerHeight: 600, visibleMaxY: 800, clipOriginY: 200))
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(pinCount, 0)

        // 用户滚轮滚回底部 → 恢复跟随，再次增高会贴底
        let backAtBottom = UDTranscriptScrollSnapshot(contentHeight: 1_600, containerHeight: 600, visibleMaxY: 1_600, clipOriginY: 1_000)
        controller.handleBoundsDidChange(snapshot: backAtBottom)
        XCTAssertTrue(controller.followsTail)
        controller.handleGeometryDidChange(snapshot: UDTranscriptScrollSnapshot(
            contentHeight: 1_800, containerHeight: 600, visibleMaxY: 1_600, clipOriginY: 1_000))
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(pinCount, 1)
    }

    #if os(macOS)
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        for window in windows {
            window.contentView = NSView()
            window.orderOut(nil)
        }
        windows.removeAll()
    }

    private func host<V: View>(_ view: V, size: NSSize = NSSize(width: 420, height: 320)) -> NSHostingView<V> {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        windows.append(window)
        hosting.layoutSubtreeIfNeeded()
        return hosting
    }

    private func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews {
            if let found = firstScrollView(in: sub) { return found }
        }
        return nil
    }

    private func snapshot(of scroll: NSScrollView) -> UDTranscriptScrollSnapshot? {
        guard let doc = scroll.documentView else { return nil }
        let clip = scroll.contentView
        let insets = scroll.contentInsets
        return UDTranscriptNativeScrollMath.macOSSnapshot(
            documentHeight: doc.frame.height,
            visibleRect: clip.documentVisibleRect,
            topInset: insets.top,
            bottomInset: insets.bottom,
            isFlipped: doc.isFlipped,
            clipOriginY: clip.bounds.origin.y)
    }

    /// 真实 NSScrollView 端到端验证：
    /// 1) 贴底状态下流式内容增高时，不走 `ScrollViewReader`，底层 `NSClipView` 自动追到底部；
    /// 2) 用户上翻阅读后，内容继续增高不再把视口拽回底部；
    /// 3) live scroll 通知不会引起行视图重新求值（跟随状态非 `@State`）。
    func testLiveTranscriptPinsViaNativeScrollViewAndRespectsUserScroll() async throws {
        let model = LiveTranscriptModel(rowCount: 40, footerHeight: 20)
        var builtCount = 0
        let hosting = host(LiveTranscriptHostView(model: model, onRowBuilt: { _ in builtCount += 1 }))
        for _ in 0..<6 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        let scroll = try XCTUnwrap(firstScrollView(in: hosting), "UDAgentTranscript 必须挂载在 NSScrollView 里")
        let initial = try XCTUnwrap(snapshot(of: scroll))
        XCTAssertGreaterThan(initial.contentHeight, initial.containerHeight + 200, "自证内容确实超过视口可滚")

        // 先确保起点贴底
        let clip = scroll.contentView
        let doc = try XCTUnwrap(scroll.documentView)
        let bottomY = UDTranscriptNativeScrollMath.macOSTargetBottomOriginY(
            documentHeight: doc.frame.height, clipHeight: clip.bounds.height,
            topInset: scroll.contentInsets.top, bottomInset: scroll.contentInsets.bottom, isFlipped: doc.isFlipped)
        let constrainedBottom = clip.constrainBoundsRect(
            NSRect(origin: NSPoint(x: clip.bounds.origin.x, y: bottomY), size: clip.bounds.size))
        clip.scroll(to: constrainedBottom.origin)
        scroll.reflectScrolledClipView(clip)
        try await Task.sleep(for: .milliseconds(30))

        // 1) 流式增高 footer 240pt → 等待 100ms 合并窗口后应仍贴底
        model.footerHeight = 260
        for _ in 0..<8 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
        let afterGrowth = try XCTUnwrap(snapshot(of: scroll))
        XCTAssertGreaterThan(afterGrowth.contentHeight, initial.contentHeight + 180)
        XCTAssertTrue(afterGrowth.tailGeometry.isNearBottom,
                      "贴底态下内容增高应由原生 NSScrollView 自动补滚到底部（visibleMaxY=\(afterGrowth.visibleMaxY), contentHeight=\(afterGrowth.contentHeight)）")

        // 2) 用户滚动通知不触发行视图重求
        let builtBeforeScrollNotifications = builtCount
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(builtCount, builtBeforeScrollNotifications,
                       "滚动起停不改 SwiftUI @State，不应导致 UDAgentTranscript 重建行视图")

        // 3) 模拟用户翻回顶部区域，再增高 footer → 不应被拽回底部
        let topY: CGFloat = doc.isFlipped ? 0 : max(0, doc.frame.height - clip.bounds.height)
        let constrainedTop = clip.constrainBoundsRect(
            NSRect(origin: NSPoint(x: clip.bounds.origin.x, y: topY), size: clip.bounds.size))
        clip.scroll(to: constrainedTop.origin)
        scroll.reflectScrolledClipView(clip)
        try await Task.sleep(for: .milliseconds(30))
        let atTop = try XCTUnwrap(snapshot(of: scroll))
        XCTAssertFalse(atTop.tailGeometry.isNearBottom, "自证已滚离底部")

        model.footerHeight = 520
        for _ in 0..<8 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
        let afterAwayGrowth = try XCTUnwrap(snapshot(of: scroll))
        XCTAssertFalse(afterAwayGrowth.tailGeometry.isNearBottom,
                       "用户滚离底部阅读时，流式增高不能把视口拽回底部")
    }

    /// 契约闸门：调用方注入的任意自定义 `EnvironmentKey` 与 `@Observable` 环境对象必须完整透传到
    /// `row` / `footer` / `empty` 三个闭包。
    func testTranscriptPreservesCustomEnvironmentKeysAndObservableObjects() async throws {
        var observed: [(String, String, String)] = []
        let envObject = CustomEnvObject(tag: "obs-42")
        let rows = [LiveTranscriptModel.Item(id: 1)]
        let view = UDAgentTranscript(rows: rows) { _ in
            EnvProbeRow { key, obj in observed.append(("row", key, obj)) }
        } footer: {
            EnvProbeRow { key, obj in observed.append(("footer", key, obj)) }
        } empty: {
            EmptyView()
        }
        .environment(\.customTranscriptTag, "custom-key")
        .environment(envObject)

        let hosting = host(view)
        for _ in 0..<4 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(observed.contains { $0.0 == "row" && $0.1 == "custom-key" && $0.2 == "obs-42" },
                      "row 闭包应收到完整的自定义 EnvironmentKey 与 @Observable 对象")
        XCTAssertTrue(observed.contains { $0.0 == "footer" && $0.1 == "custom-key" && $0.2 == "obs-42" },
                      "footer 闭包应收到完整的自定义 EnvironmentKey 与 @Observable 对象")
    }
    #endif
}

#if os(macOS)
@MainActor
@Observable
private final class LiveTranscriptModel {
    struct Item: Identifiable { let id: Int }
    var rows: [Item]
    var footerHeight: CGFloat
    init(rowCount: Int, footerHeight: CGFloat = 20) {
        self.rows = (0..<rowCount).map(Item.init)
        self.footerHeight = footerHeight
    }
}

private struct LiveTranscriptHostView: View {
    let model: LiveTranscriptModel
    let onRowBuilt: (Int) -> Void

    var body: some View {
        UDAgentTranscript(rows: model.rows, spacing: 8) { item in
            let _ = onRowBuilt(item.id)
            Text("row \(item.id)")
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 28)
        } footer: {
            LiveFooterView(model: model)
        } empty: {
            Text("empty")
        }
    }
}

private struct LiveFooterView: View {
    let model: LiveTranscriptModel
    var body: some View {
        Color.clear.frame(height: model.footerHeight)
    }
}

@MainActor
@Observable
private final class CustomEnvObject {
    var tag: String
    init(tag: String) { self.tag = tag }
}

private struct EnvProbeRow: View {
    @Environment(\.customTranscriptTag) private var customTag
    @Environment(CustomEnvObject.self) private var envObject
    let onRead: (String, String) -> Void
    var body: some View {
        let _ = onRead(customTag, envObject.tag)
        Text("\(customTag)-\(envObject.tag)")
    }
}

private extension EnvironmentValues {
    var customTranscriptTag: String {
        get { self[TranscriptTestCustomKey.self] }
        set { self[TranscriptTestCustomKey.self] = newValue }
    }
}

private struct TranscriptTestCustomKey: EnvironmentKey {
    static let defaultValue = "default"
}
#endif
