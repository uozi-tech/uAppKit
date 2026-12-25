#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
import UPaneTree
@testable import UPaneGroups

/// 分隔条 AppKit 拖拽几何、实时拖放零重求隔离、窗口缩放零重求与焦点细粒度隔离的回归测试。
@MainActor
final class UPaneSplitterAndLiveResizeTests: XCTestCase {
    /// 机器上没有辅助功能客户端时 SwiftUI 不生成 AX 树（Mac Studio 就没有），测试里自己打开。
    override class func setUp() {
        super.setUp()
        MainActor.assumeIsolated {
            NSApplication.shared.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        }
    }


    // MARK: - 辅助夹具

    final class MarkerView: NSView {
        let tabID: UUID
        init(tabID: UUID) {
            self.tabID = tabID
            super.init(frame: .zero)
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }
    }

    struct Marker: NSViewRepresentable {
        let tabID: UUID
        func makeNSView(context: Context) -> MarkerView { MarkerView(tabID: tabID) }
        func updateNSView(_ nsView: MarkerView, context: Context) {}
    }

    private func markers(in view: NSView) -> [MarkerView] {
        (view as? MarkerView).map { [$0] } ?? view.subviews.flatMap { markers(in: $0) }
    }

    private func trackingViews(in view: NSView) -> [UPaneSplitterTrackingView] {
        (view as? UPaneSplitterTrackingView).map { [$0] } ?? view.subviews.flatMap { trackingViews(in: $0) }
    }

    private func host<V: View>(_ view: V, size: NSSize = NSSize(width: 800, height: 600)) -> (NSWindow, NSHostingView<V>) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hostView = NSHostingView(rootView: view)
        window.contentView = hostView
        window.layoutIfNeeded()
        hostView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        return (window, hostView)
    }

    private func settle(_ hostView: NSView, _ window: NSWindow) {
        window.layoutIfNeeded()
        hostView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    }

    private func mouseEvent(_ type: NSEvent.EventType, at windowPoint: NSPoint, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(
            with: type,
            location: windowPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
    }

    private func splitIDs(in node: LayoutNode) -> [UUID] {
        switch node {
        case .leaf: return []
        case .split(let s): return [s.id] + splitIDs(in: s.first) + splitIDs(in: s.second)
        }
    }

    private func fraction(of splitID: UUID, in node: LayoutNode) -> Double? {
        switch node {
        case .leaf: return nil
        case .split(let s):
            if s.id == splitID { return s.fraction }
            return fraction(of: splitID, in: s.first) ?? fraction(of: splitID, in: s.second)
        }
    }

    // MARK: - AppKit 分隔条拖拽几何与生命周期

    func testScreenDeltaMapsAppKitCoordinatesToLayoutAxes() {
        let origin = CGPoint(x: 200, y: 300)
        // 竖线左右拖：右正左负，垂直移动忽略
        XCTAssertEqual(UPaneSplitter.screenDelta(orientation: .vertical, from: origin, to: CGPoint(x: 280, y: 999)), 80)
        XCTAssertEqual(UPaneSplitter.screenDelta(orientation: .vertical, from: origin, to: CGPoint(x: 160, y: 100)), -40)
        // 横线上下拖：AppKit 屏幕 Y 向上增大，布局向下增大 → 向下拖（y 减小）为正
        XCTAssertEqual(UPaneSplitter.screenDelta(orientation: .horizontal, from: origin, to: CGPoint(x: 999, y: 240)), 60)
        XCTAssertEqual(UPaneSplitter.screenDelta(orientation: .horizontal, from: origin, to: CGPoint(x: 50, y: 350)), -50)
    }

    func testTrackingViewDragUpdatesFractionClampsAndDeduplicates() {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = UPaneSplitterTrackingView(frame: NSRect(x: 400, y: 0, width: 6, height: 600))
        let interaction = UPaneSplitterInteractionState()
        var current = 0.5
        var writes: [Double] = []
        view.orientation = .vertical
        view.minFraction = 0.15
        view.maxFraction = 0.85
        view.interaction = interaction
        view.readFraction = { current }
        view.readTotalLength = { 800 }
        view.writeFraction = {
            current = $0
            writes.append($0)
        }
        window.contentView?.addSubview(view)
        defer { window.contentView = nil }

        view.mouseDown(with: mouseEvent(.leftMouseDown, at: NSPoint(x: 403, y: 300), in: window))
        XCTAssertTrue(view.isDragging)
        XCTAssertTrue(interaction.isDragging)

        // 向右拖 80pt → 0.6
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: NSPoint(x: 483, y: 300), in: window))
        // 只纵向移动 → 比例不变，必须去重不写
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: NSPoint(x: 483, y: 450), in: window))
        // 拖超上限 → 夹到 0.85
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: NSPoint(x: 900, y: 300), in: window))
        // 继续往右拖仍被夹在 0.85 → 必须去重不写
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: NSPoint(x: 960, y: 300), in: window))

        view.mouseUp(with: mouseEvent(.leftMouseUp, at: NSPoint(x: 960, y: 300), in: window))

        XCTAssertFalse(view.isDragging)
        XCTAssertFalse(interaction.isDragging)
        XCTAssertEqual(writes.count, 2, "重复或越界夹紧的帧不该重复回调 writeFraction：\(writes)")
        XCTAssertEqual(writes[0], 0.6, accuracy: 1e-9)
        XCTAssertEqual(writes[1], 0.85, accuracy: 1e-9)
    }

    func testTrackingViewHorizontalDragIncreasesFractionWhenMovingDown() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = UPaneSplitterTrackingView(frame: NSRect(x: 0, y: 300, width: 800, height: 6))
        var current = 0.5
        view.orientation = .horizontal
        view.readFraction = { current }
        view.readTotalLength = { 600 }
        view.writeFraction = { current = $0 }
        window.contentView?.addSubview(view)
        defer { window.contentView = nil }

        view.mouseDown(with: mouseEvent(.leftMouseDown, at: NSPoint(x: 400, y: 303), in: window))
        // AppKit 窗口坐标向下移动 60pt（303 → 243）→ 上方窗格拉高 10%
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: NSPoint(x: 400, y: 243), in: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: NSPoint(x: 400, y: 243), in: window))

        XCTAssertEqual(current, 0.6, accuracy: 1e-9)
    }

    func testTrackingViewClearsDragAndHoverWhenRemovedFromWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = UPaneSplitterTrackingView(frame: NSRect(x: 400, y: 0, width: 6, height: 600))
        let interaction = UPaneSplitterInteractionState()
        view.interaction = interaction
        view.readTotalLength = { 800 }
        window.contentView?.addSubview(view)
        defer { window.contentView = nil }

        let enterEvent = NSEvent.enterExitEvent(
            with: .mouseEntered,
            location: NSPoint(x: 403, y: 300),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            trackingNumber: 1,
            userData: nil
        )!
        view.mouseEntered(with: enterEvent)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: NSPoint(x: 403, y: 300), in: window))
        XCTAssertTrue(interaction.isHovering)
        XCTAssertTrue(interaction.isDragging)

        view.removeFromSuperview()
        XCTAssertFalse(view.isDragging)
        XCTAssertFalse(interaction.isDragging)
        XCTAssertFalse(interaction.isHovering)
    }

    // MARK: - 实时拖分隔条：零 body 重求 + 帧精准跟手

    func testLiveSplitterResizeUpdatesFramesWithoutReinvokingAnyBodyClosures() throws {
        final class Calls: @unchecked Sendable {
            var content = 0
            var descriptor = 0
            var emptyGroup = 0
            var stripAccessory = 0
        }
        let calls = Calls()
        let dragState = UPaneDragState()

        let model = UPaneGroupsModel<TestPayload>()
        let aBg = model.openTab { UPaneTab(payload: .scratch, customTitle: "a-bg") }
        let aFront = model.openTab { UPaneTab(payload: .scratch, customTitle: "a-front") }
        let g1 = try XCTUnwrap(model.activeGroupID)
        model.splitGroup(g1, direction: .horizontal)
        let g2 = try XCTUnwrap(model.activeGroupID)
        let bTab = model.openTab { UPaneTab(payload: .scratch, customTitle: "b") }
        // 右侧再竖切出一个空组，验证空组占位与 stripAccessory 也不重求
        model.splitGroup(g2, direction: .vertical)

        let outerSplitID = try XCTUnwrap(splitIDs(in: model.root).first)

        let view = UPaneGroupArea(
            model: model,
            dragType: .plainText,
            descriptor: { tab in
                calls.descriptor += 1
                return UPaneTabDescriptor(title: tab.customTitle ?? "tab", icon: .system("doc"))
            },
            content: { tab, _ in
                calls.content += 1
                return Marker(tabID: tab.id)
            },
            emptyGroup: { _ in
                calls.emptyGroup += 1
                return Color.clear
            },
            onRequestClose: { _ in },
            stripAccessory: { _ in
                calls.stripAccessory += 1
                return EmptyView()
            }
        ).withDragState(dragState)

        let (window, hostView) = host(view, size: NSSize(width: 800, height: 600))
        defer { window.contentView = nil }

        let beforeMarkers = Dictionary(uniqueKeysWithValues: markers(in: hostView).map { ($0.tabID, $0) })
        XCTAssertEqual(Set(beforeMarkers.keys), [aBg, aFront, bTab])

        let beforeContent = calls.content
        let beforeDescriptor = calls.descriptor
        let beforeEmpty = calls.emptyGroup
        let beforeAccessory = calls.stripAccessory

        // 模拟 15 帧连续拖动分隔条
        for step in 1...15 {
            let f = 0.25 + Double(step) * 0.03   // 最终停在 0.70
            model.setFraction(f, splitID: outerSplitID)
            window.layoutIfNeeded()
            hostView.layoutSubtreeIfNeeded()
        }
        settle(hostView, window)

        XCTAssertEqual(calls.content, beforeContent,
                       "拖分隔条重求了 \(calls.content - beforeContent) 次面板 content")
        XCTAssertEqual(calls.descriptor, beforeDescriptor,
                       "拖分隔条重求了 \(calls.descriptor - beforeDescriptor) 次标签 descriptor")
        XCTAssertEqual(calls.emptyGroup, beforeEmpty,
                       "拖分隔条重求了 \(calls.emptyGroup - beforeEmpty) 次 emptyGroup")
        XCTAssertEqual(calls.stripAccessory, beforeAccessory,
                       "拖分隔条重求了 \(calls.stripAccessory - beforeAccessory) 次 stripAccessory")

        // 实例身份不变 + 帧精准更新到 fraction = 0.70（800 × 0.70 = 560，右侧起点 566）
        let afterMarkers = Dictionary(uniqueKeysWithValues: markers(in: hostView).map { ($0.tabID, $0) })
        for id in [aBg, aFront, bTab] {
            XCTAssertTrue(beforeMarkers[id] === afterMarkers[id], "拖分隔条绝不能重建面板 NSView")
        }
        let leftFrame = try XCTUnwrap(afterMarkers[aFront]).convert(try XCTUnwrap(afterMarkers[aFront]).bounds, to: hostView)
        let rightFrame = try XCTUnwrap(afterMarkers[bTab]).convert(try XCTUnwrap(afterMarkers[bTab]).bounds, to: hostView)
        XCTAssertEqual(leftFrame.width, 560, accuracy: 1.0, "左面板宽度应跟到 560：\(leftFrame)")
        XCTAssertEqual(rightFrame.minX, 566, accuracy: 1.0, "右面板应从 566 开始：\(rightFrame)")
        XCTAssertEqual(try XCTUnwrap(dragState.groupBounds[g1]).width, 560, accuracy: 1.0,
                       "groupBounds 也要跟着最新尺寸更新")
    }

    /// 拖外层分隔条改变了内层分隔条的可用轴长后，再拖内层分隔条必须按新的总长算比例，
    /// 且全程由原生 `UPaneSplitterTrackingView` 驱动、零 content / descriptor 重求。
    func testDraggingOuterSplitterUpdatesInnerSplitterLiveTotalLength() throws {
        final class Calls: @unchecked Sendable {
            var content = 0
            var descriptor = 0
        }
        let calls = Calls()

        let model = UPaneGroupsModel<TestPayload>()
        model.openTab { UPaneTab(payload: .scratch, customTitle: "left") }
        let g1 = try XCTUnwrap(model.activeGroupID)
        model.splitGroup(g1, direction: .horizontal)
        let g2 = try XCTUnwrap(model.activeGroupID)
        model.openTab { UPaneTab(payload: .scratch, customTitle: "mid") }
        model.splitGroup(g2, direction: .horizontal)
        model.openTab { UPaneTab(payload: .scratch, customTitle: "right") }

        let ids = splitIDs(in: model.root)
        XCTAssertEqual(ids.count, 2)
        let outerSplitID = ids[0]
        let innerSplitID = ids[1]

        let view = UPaneGroupArea(
            model: model,
            dragType: .plainText,
            descriptor: { tab in
                calls.descriptor += 1
                return UPaneTabDescriptor(title: tab.customTitle ?? "tab")
            },
            content: { tab, _ in
                calls.content += 1
                return Marker(tabID: tab.id)
            },
            emptyGroup: { _ in Color.clear },
            onRequestClose: { _ in }
        )

        let (window, hostView) = host(view, size: NSSize(width: 800, height: 600))
        defer { window.contentView = nil }

        // 先把外层从 0.5 缩到 0.25：右侧子树总宽从 394 变成 800 - 200 - 6 = 594
        model.setFraction(0.25, splitID: outerSplitID)
        settle(hostView, window)

        let beforeContent = calls.content
        let beforeDescriptor = calls.descriptor

        // 找横坐标更大的那枚（内层）分隔条追踪视图
        let splitters = trackingViews(in: hostView).sorted {
            $0.convert($0.bounds, to: hostView).minX < $1.convert($1.bounds, to: hostView).minX
        }
        XCTAssertEqual(splitters.count, 2)
        let innerSplitter = splitters[1]

        let expectedInnerTotal: CGFloat = 800 - 200 - LayoutNode.splitterThickness   // 594
        let startPt = NSPoint(x: 500, y: 300)
        let dragPt = NSPoint(x: 500 + expectedInnerTotal * 0.10, y: 300)
        innerSplitter.mouseDown(with: mouseEvent(.leftMouseDown, at: startPt, in: window))
        innerSplitter.mouseDragged(with: mouseEvent(.leftMouseDragged, at: dragPt, in: window))
        innerSplitter.mouseUp(with: mouseEvent(.leftMouseUp, at: dragPt, in: window))
        settle(hostView, window)

        let innerFraction = try XCTUnwrap(fraction(of: innerSplitID, in: model.root))
        XCTAssertEqual(innerFraction, 0.60, accuracy: 0.005,
                       "内层分隔条必须按最新总宽 \(expectedInnerTotal) 换算比例，而不是旧的 394")
        XCTAssertEqual(calls.content, beforeContent, "真实拖拽追踪视图期间面板 content 不该重求")
        XCTAssertEqual(calls.descriptor, beforeDescriptor, "真实拖拽追踪视图期间标签 descriptor 不该重求")
    }

    func testWindowResizeUpdatesFramesWithoutReinvokingContentOrDescriptor() throws {
        final class Calls: @unchecked Sendable {
            var content = 0
            var descriptor = 0
        }
        let calls = Calls()

        let model = UPaneGroupsModel<TestPayload>()
        let a = model.openTab { UPaneTab(payload: .scratch, customTitle: "a") }
        let g1 = try XCTUnwrap(model.activeGroupID)
        model.splitGroup(g1, direction: .horizontal)
        let b = model.openTab { UPaneTab(payload: .scratch, customTitle: "b") }

        let view = UPaneGroupArea(
            model: model,
            dragType: .plainText,
            descriptor: { tab in
                calls.descriptor += 1
                return UPaneTabDescriptor(title: tab.customTitle ?? "tab")
            },
            content: { tab, _ in
                calls.content += 1
                return Marker(tabID: tab.id)
            },
            emptyGroup: { _ in Color.clear },
            onRequestClose: { _ in }
        )

        let (window, hostView) = host(view, size: NSSize(width: 800, height: 600))
        defer { window.contentView = nil }

        let beforeContent = calls.content
        let beforeDescriptor = calls.descriptor

        window.setContentSize(NSSize(width: 1000, height: 700))
        settle(hostView, window)

        XCTAssertEqual(calls.content, beforeContent, "窗口缩放不该重求面板 content")
        XCTAssertEqual(calls.descriptor, beforeDescriptor, "窗口缩放不该重求标签 descriptor")

        let frames = Dictionary(uniqueKeysWithValues: markers(in: hostView).map {
            ($0.tabID, $0.convert($0.bounds, to: hostView))
        })
        XCTAssertEqual(try XCTUnwrap(frames[a]).width, 500, accuracy: 1.0)
        XCTAssertEqual(try XCTUnwrap(frames[b]).minX, 506, accuracy: 1.0)
    }

    func testLiveSplitterResizeInWellsModeUpdatesInsetFramesWithoutBodyReevaluation() throws {
        final class Calls: @unchecked Sendable {
            var content = 0
            var descriptor = 0
        }
        let calls = Calls()

        let model = UPaneGroupsModel<TestPayload>()
        let a = model.openTab { UPaneTab(payload: .scratch, customTitle: "a") }
        let g1 = try XCTUnwrap(model.activeGroupID)
        model.splitGroup(g1, direction: .horizontal)
        let b = model.openTab { UPaneTab(payload: .scratch, customTitle: "b") }
        let splitID = try XCTUnwrap(splitIDs(in: model.root).first)

        let view = UPaneGroupArea(
            model: model,
            dragType: .plainText,
            descriptor: { tab in
                calls.descriptor += 1
                return UPaneTabDescriptor(title: tab.customTitle ?? "tab")
            },
            content: { tab, _ in
                calls.content += 1
                return Marker(tabID: tab.id)
            },
            emptyGroup: { _ in Color.clear },
            onRequestClose: { _ in }
        )
        .uPaneGroupStyle(.card)
        .uPaneGroupWells(true)

        let (window, hostView) = host(view, size: NSSize(width: 800, height: 600))
        defer { window.contentView = nil }

        let beforeContent = calls.content
        let beforeDescriptor = calls.descriptor

        model.setFraction(0.30, splitID: splitID)
        settle(hostView, window)

        XCTAssertEqual(calls.content, beforeContent)
        XCTAssertEqual(calls.descriptor, beforeDescriptor)

        let inset = UPaneWellMetrics.inset
        let frames = Dictionary(uniqueKeysWithValues: markers(in: hostView).map {
            ($0.tabID, $0.convert($0.bounds, to: hostView))
        })
        let left = try XCTUnwrap(frames[a])
        let right = try XCTUnwrap(frames[b])
        // 左窗格：leading 缩 6pt，trailing 贴分隔条不缩 → 宽 = 240 - 6 = 234
        XCTAssertEqual(left.minX, inset, accuracy: 1.0)
        XCTAssertEqual(left.width, 800 * 0.30 - inset, accuracy: 1.0)
        // 右窗格：leading 贴分隔条不缩（起点 246），trailing 缩 6pt → 宽 = (800 - 246) - 6 = 548
        XCTAssertEqual(right.minX, 800 * 0.30 + LayoutNode.splitterThickness, accuracy: 1.0)
        XCTAssertEqual(right.width, 800 - (800 * 0.30 + LayoutNode.splitterThickness) - inset, accuracy: 1.0)
    }

    // MARK: - 切活动组：只更新新旧两格前台，不动后台标签与第三组

    func testFocusingAnotherGroupDoesNotReinvokeBackgroundOrUnaffectedGroupDescriptors() throws {
        final class Calls: @unchecked Sendable {
            var content = 0
            var descriptorByTab: [UUID: Int] = [:]
        }
        let calls = Calls()

        let model = UPaneGroupsModel<TestPayload>()
        let aBg = model.openTab { UPaneTab(payload: .scratch, customTitle: "a-bg") }
        let aFront = model.openTab { UPaneTab(payload: .scratch, customTitle: "a-front") }
        let g1 = try XCTUnwrap(model.activeGroupID)

        model.splitGroup(g1, direction: .horizontal)
        let g2 = try XCTUnwrap(model.activeGroupID)
        let bBg = model.openTab { UPaneTab(payload: .scratch, customTitle: "b-bg") }
        let bFront = model.openTab { UPaneTab(payload: .scratch, customTitle: "b-front") }

        model.splitGroup(g2, direction: .vertical)
        let cBg = model.openTab { UPaneTab(payload: .scratch, customTitle: "c-bg") }
        let cFront = model.openTab { UPaneTab(payload: .scratch, customTitle: "c-front") }

        let view = UPaneGroupArea(
            model: model,
            dragType: .plainText,
            descriptor: { tab in
                calls.descriptorByTab[tab.id, default: 0] += 1
                return UPaneTabDescriptor(title: tab.customTitle ?? "tab")
            },
            content: { tab, _ in
                calls.content += 1
                return Marker(tabID: tab.id)
            },
            emptyGroup: { _ in Color.clear },
            onRequestClose: { _ in }
        )

        let (window, hostView) = host(view)
        defer { window.contentView = nil }

        let beforeContent = calls.content
        let beforeDesc = calls.descriptorByTab

        // 焦点从 g3 切到 g1：g2 的所有标签与所有组的后台标签都不应重求 descriptor
        model.focusGroup(g1)
        settle(hostView, window)

        XCTAssertEqual(calls.content, beforeContent)
        XCTAssertEqual(calls.descriptorByTab[aBg], beforeDesc[aBg], "g1 后台标签不该重求")
        XCTAssertEqual(calls.descriptorByTab[bBg], beforeDesc[bBg], "第三组后台标签不该重求")
        XCTAssertEqual(calls.descriptorByTab[bFront], beforeDesc[bFront], "第三组前台标签不该重求")
        XCTAssertEqual(calls.descriptorByTab[cBg], beforeDesc[cBg], "g3 后台标签不该重求")
        _ = (aFront, cFront)
    }

    // MARK: - 区域内分隔条 VoiceOver 滑杆同步

    func testAreaSplitterIsAccessibleSliderAndTracksFractionUpdates() throws {
        _ = NSApplication.shared
        NSApp.finishLaunching()

        let model = UPaneGroupsModel<TestPayload>()
        model.openTab { UPaneTab(payload: .scratch, customTitle: "a") }
        let g1 = try XCTUnwrap(model.activeGroupID)
        model.splitGroup(g1, direction: .horizontal)
        model.openTab { UPaneTab(payload: .scratch, customTitle: "b") }
        let splitID = try XCTUnwrap(splitIDs(in: model.root).first)

        let view = UPaneGroupArea(
            model: model,
            dragType: .plainText,
            descriptor: { tab in UPaneTabDescriptor(title: tab.customTitle ?? "tab") },
            content: { _, _ in Color.clear },
            emptyGroup: { _ in Color.clear },
            onRequestClose: { _ in }
        )

        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 800, height: 600))
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        defer { window.contentView = NSView(); window.orderOut(nil) }

        func axNodes(in root: NSObject, depth: Int = 0) -> [NSObject] {
            guard depth < 40 else { return [] }
            let children = (root.value(forKey: "accessibilityChildren") as? [NSObject]) ?? []
            return [root] + children.flatMap { axNodes(in: $0, depth: depth + 1) }
        }
        func waitUntil(_ condition: () -> Bool) -> Bool {
            for _ in 0..<200 {
                if condition() { return true }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
            }
            return condition()
        }

        let content = try XCTUnwrap(window.contentView)
        let name = String(localized: "调整左右分组宽度", bundle: ModuleBundle.bundle)
        var slider: NSObject?
        XCTAssertTrue(waitUntil {
            slider = axNodes(in: content).first {
                ($0.value(forKey: "accessibilityRole") as? String) == NSAccessibility.Role.slider.rawValue
                    && ($0.value(forKey: "accessibilityLabel") as? String) == name
            }
            return slider != nil
        })

        let initialVal = (try XCTUnwrap(slider).value(forKey: "accessibilityValue") as? NSNumber)?.doubleValue ?? -1
        XCTAssertEqual(initialVal, 0.5, accuracy: 0.001)

        _ = (try XCTUnwrap(slider) as AnyObject).accessibilityPerformIncrement?()
        XCTAssertTrue(waitUntil { abs((self.fraction(of: splitID, in: model.root) ?? 0) - 0.55) < 0.001 })

        model.setFraction(0.30, splitID: splitID)
        XCTAssertTrue(waitUntil {
            let current = axNodes(in: content).first {
                ($0.value(forKey: "accessibilityRole") as? String) == NSAccessibility.Role.slider.rawValue
                    && ($0.value(forKey: "accessibilityLabel") as? String) == name
            }
            let val = (current?.value(forKey: "accessibilityValue") as? NSNumber)?.doubleValue ?? -1
            return abs(val - 0.30) < 0.001
        })
    }

    // MARK: - 拓扑与凹槽内缩一致性

    func testTopologyOuterEdgesMatchGeometricWellInsetsAcrossNestedSplits() {
        let g1 = UUID(), g2 = UUID(), g3 = UUID(), g4 = UUID()
        let left = LayoutNode.split(SplitNode(id: UUID(), direction: .vertical, fraction: 0.4,
                                              first: .leaf(paneID: g1), second: .leaf(paneID: g2)))
        let right = LayoutNode.split(SplitNode(id: UUID(), direction: .vertical, fraction: 0.6,
                                               first: .leaf(paneID: g3), second: .leaf(paneID: g4)))
        let root = LayoutNode.split(SplitNode(id: UUID(), direction: .horizontal, fraction: 0.5,
                                              first: left, second: right))

        let topology = UPaneLayoutTopology(root: root)
        let areaSize = CGSize(width: 900, height: 600)
        let frames = root.frames(in: CGRect(origin: .zero, size: areaSize))

        for stripHeight in [CGFloat(0), CGFloat(36)] {
            for pane in frames.panes {
                let expected = UPaneGroupGeometry.wellInsets(
                    paneRect: pane.rect, areaSize: areaSize, stripHeight: stripHeight)
                let actual = UPaneGroupGeometry.wellInsets(
                    outerEdges: topology.outerEdgesByPaneID[pane.paneID]!, stripHeight: stripHeight)
                XCTAssertEqual(actual, expected, "pane \(pane.paneID) stripHeight=\(stripHeight)")
            }
        }
    }

    func testSetFractionPreservesTopologyAndSkipsNoOpWrites() throws {
        let model = UPaneGroupsModel<TestPayload>()
        let g1 = try XCTUnwrap(model.activeGroupID)
        model.splitGroup(g1, direction: .horizontal)
        let splitID = try XCTUnwrap(splitIDs(in: model.root).first)

        let topologyBefore = model.layoutTopology
        let box = model.fractionBox(for: splitID)
        XCTAssertEqual(box.fraction, 0.5, accuracy: 1e-9)

        model.setFraction(0.35, splitID: splitID)
        XCTAssertEqual(model.layoutTopology, topologyBefore)
        XCTAssertEqual(model.currentFraction(for: splitID), 0.35, accuracy: 1e-9)
        XCTAssertEqual(box.fraction, 0.35, accuracy: 1e-9)

        // 写回相同值不应产生变更
        let rootSnapshot = model.root
        model.setFraction(0.35, splitID: splitID)
        XCTAssertEqual(model.root, rootSnapshot)
    }

    // MARK: - 标签 chip 悬停不重求 descriptor

    func testTabChipHoverStateIsIsolatedFromDescriptor() {
        final class Calls: @unchecked Sendable { var descriptor = 0 }
        let calls = Calls()
        let dragState = UPaneDragState()
        let tabID = UUID()
        let groupID = UUID()
        let hoverBox = UPaneChipHoverState()

        let chip = UPaneTabChip<EmptyView>(
            tabID: tabID,
            isTransient: false,
            customTitle: nil,
            activity: .inactive,
            descriptor: {
                calls.descriptor += 1
                return UPaneTabDescriptor(title: "query.sql", icon: .system("doc"))
            },
            tabMenu: { EmptyView() },
            dragState: dragState,
            dragType: .plainText,
            groupID: groupID,
            stripHeight: 38,
            style: .classic,
            onActivate: {},
            onClose: {},
            tabs: { [tabID] },
            onReorder: { _, _ in },
            onCommit: { _, _ in }
        ).withHoverState(hoverBox)

        let (window, hostView) = host(chip, size: NSSize(width: 200, height: 38))
        defer { window.contentView = nil }

        let before = calls.descriptor
        XCTAssertGreaterThanOrEqual(before, 1)
        hoverBox.isHoveringChip = true
        settle(hostView, window)
        hoverBox.isHoveringClose = true
        settle(hostView, window)
        hoverBox.isHoveringClose = false
        hoverBox.isHoveringChip = false
        settle(hostView, window)
        XCTAssertEqual(calls.descriptor, before, "悬停标签与关闭按钮绝不该重求 descriptor")
    }
}
#endif
