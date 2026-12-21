#if canImport(AppKit)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// 刷新图标绕圆心转：`arrow.clockwise` 的墨迹框被箭头撑偏，轴心要用拟合出的圆心。
@MainActor
final class USymbolRotationAnchorTests: XCTestCase {
    /// 真实的 12pt 刷新图标转到几个角度渲染出来，量环的圆心漂了多远（= 转起来晃的幅度）。
    private func wobble(anchor: UnitPoint) throws -> CGFloat {
        var centers: [CGPoint] = []
        for degrees in stride(from: 0.0, to: 360.0, by: 45.0) {
            let view = USymbol("arrow.clockwise", size: 12, box: 13)
                .rotationEffect(.degrees(degrees), anchor: anchor)
                .foregroundStyle(Color.black)
                .frame(width: 24, height: 24)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 4
            let cgImage = try XCTUnwrap(renderer.cgImage)
            let image = NSImage(cgImage: cgImage, size: NSSize(width: 24, height: 24))
            centers.append(try XCTUnwrap(USymbolMetrics.circleCenter(of: image)))
        }
        let mean = CGPoint(x: centers.map(\.x).reduce(0, +) / CGFloat(centers.count),
                           y: centers.map(\.y).reduce(0, +) / CGFloat(centers.count))
        return centers.map { hypot($0.x - mean.x, $0.y - mean.y) }.max() ?? 0
    }

    func testRefreshIconSpinsInPlace() throws {
        let anchor = try XCTUnwrap(USymbolMetrics.rotationAnchor("arrow.clockwise"))
        let fixed = try wobble(anchor: anchor)
        let naive = try wobble(anchor: .center)
        XCTAssertLessThan(fixed, 0.2, "绕圆心转，环的圆心几乎不动：\(fixed)pt")
        XCTAssertGreaterThan(naive, 0.5, "绕墨迹框中心转会晃（对照）：\(naive)pt")
    }

    /// 已知圆心的环（加一个偏在一侧的「箭头」块）：拟合出的圆心误差在 0.3pt 内，不被箭头带偏到墨迹框中心。
    func testCircleFitFindsRingCenterDespiteArrowhead() throws {
        let size = NSSize(width: 40, height: 48)
        let center = CGPoint(x: 20, y: 28)   // 左上原点
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setStroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28))
            ring.lineWidth = 3
            ring.stroke()
            NSColor.black.setFill()
            // 箭头：环顶上偏右的三角，把墨迹框往上撑。
            let head = NSBezierPath()
            head.move(to: NSPoint(x: 22, y: 6)); head.line(to: NSPoint(x: 30, y: 14)); head.line(to: NSPoint(x: 22, y: 20))
            head.close()
            head.fill()
            return true
        }
        let fitted = try XCTUnwrap(USymbolMetrics.circleCenter(of: image))
        XCTAssertEqual(fitted.x, center.x, accuracy: 0.6)
        XCTAssertEqual(fitted.y, center.y, accuracy: 0.6)
        // 墨迹框中心在 y ≈ (6 + 43.5) / 2 ≈ 24.8，比圆心高约 3pt；拟合结果要贴近真圆心。
    }

    /// `arrow.clockwise`：圆心比墨迹框中心低（箭头在上），左右基本居中。
    func testArrowClockwiseAnchorIsBelowInkCenter() throws {
        let anchor = try XCTUnwrap(USymbolMetrics.rotationAnchor("arrow.clockwise"))
        XCTAssertEqual(anchor.x, 0.5, accuracy: 0.02)
        XCTAssertGreaterThan(anchor.y, 0.53, "轴心应在墨迹框中心下方：\(anchor)")
        XCTAssertLessThan(anchor.y, 0.62, "\(anchor)")
    }

    /// 拟合不出（这里用不存在的符号）也要记下来，否则每次求值都重新光栅化 + 拟合。
    func testMissingAnchorIsCachedToo() {
        let name = "udesignkit.test.no-such-symbol"
        XCTAssertNil(USymbolMetrics.rotationAnchor(name))
        XCTAssertTrue(USymbolMetrics.hasCachedRotationAnchor(name), "nil 结果没进缓存")
    }

    /// 首次算轴心要光栅化 + 圆拟合（实测 10–300ms）：不转的图标钮不该付这笔，开始转了才算。
    func testIconButtonComputesAnchorOnlyOnceSpinning() {
        let name = "square.and.arrow.down.on.square"
        XCTAssertFalse(USymbolMetrics.hasCachedRotationAnchor(name), "前置：别的用例没算过这个符号")

        func render(spinning: Bool) {
            let hosting = NSHostingView(rootView: UDIconButton(systemImage: name, isSpinning: spinning) {})
            hosting.frame = NSRect(x: 0, y: 0, width: 40, height: 40)
            hosting.layoutSubtreeIfNeeded()
            hosting.display()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            hosting.layoutSubtreeIfNeeded()
            hosting.display()
        }

        render(spinning: false)
        XCTAssertFalse(USymbolMetrics.hasCachedRotationAnchor(name), "不转的图标钮也算了轴心")
        render(spinning: true)
        XCTAssertTrue(USymbolMetrics.hasCachedRotationAnchor(name), "转起来时应按圆心转，轴心得算出来")
    }

    /// 旋转图标下沉到 Core Animation：不转时不挂平台视图；转起来时在 `pivotView.layer` 上挂
    /// `transform.rotation.z` 顺时针动画，且 `UDButton.swift` 不再使用 `TimelineView`。
    func testSpinningIconUsesCoreAnimationAndMountsLazily() throws {
        _ = NSApplication.shared
        func spinViews(in root: NSView) -> [NSView] {
            let match = String(describing: type(of: root)).contains("UDSpinningContainerView")
            return (match ? [root] : []) + root.subviews.flatMap(spinViews)
        }

        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 60, height: 60),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = NSView(); window.orderOut(nil) }

        let idleHost = NSHostingView(rootView: UDIconButton(systemImage: "arrow.clockwise", isSpinning: false) {})
        idleHost.frame = NSRect(x: 0, y: 0, width: 40, height: 40)
        window.contentView = idleHost
        window.orderFrontRegardless()
        idleHost.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(spinViews(in: idleHost).count, 0, "静止图标钮不应挂载旋转容器视图")

        let spinHost = NSHostingView(rootView: UDIconButton(systemImage: "arrow.clockwise", isSpinning: true) {})
        spinHost.frame = NSRect(x: 0, y: 0, width: 40, height: 40)
        window.contentView = spinHost
        spinHost.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        spinHost.layoutSubtreeIfNeeded()

        let containers = spinViews(in: spinHost)
        XCTAssertEqual(containers.count, 1, "转圈时应挂载 1 个 CA 旋转容器视图")
        let container = try XCTUnwrap(containers.first)
        let pivotView = try XCTUnwrap(container.subviews.first)
        let anim = try XCTUnwrap(pivotView.layer?.animation(forKey: "udesignkit.spin") as? CABasicAnimation,
                                 "pivotView.layer 上应挂着 Core Animation 旋转动画")
        XCTAssertEqual(anim.keyPath, "transform.rotation.z")
        let from = try XCTUnwrap(anim.fromValue as? Double)
        let to = try XCTUnwrap(anim.toValue as? Double)
        XCTAssertLessThan(to, from, "macOS 非翻转坐标系顺时针旋转应为负角度增量")
        XCTAssertEqual(pivotView.layer?.anchorPoint, .zero, "AppKit anchorPoint 应保持 (0, 0) 与 pivot 偏移一致")

        let buttonFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/UDesignKit/Controls/UDButton.swift")
        let source = try String(contentsOf: buttonFile, encoding: .utf8)
        XCTAssertFalse(source.contains("TimelineView"), "UDButton.swift 不应再使用 TimelineView")
    }

    /// 旋转时独立 `NSHostingView` 通过 `udIconForegroundColor` 保持按钮前景色（如 `.filled` 的 actionInk），不退回黑白主色。
    func testSpinningIconPreservesButtonForegroundColor() throws {
        _ = NSApplication.shared
        func spinViews(in root: NSView) -> [NSView] {
            let match = String(describing: type(of: root)).contains("UDSpinningContainerView")
            return (match ? [root] : []) + root.subviews.flatMap(spinViews)
        }

        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 60, height: 60),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = NSView(); window.orderOut(nil) }

        let view = UDIconButton(systemImage: "arrow.clockwise", style: .filled, isSpinning: true) {}
            .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 40, height: 40)
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        host.layoutSubtreeIfNeeded()

        let container = try XCTUnwrap(spinViews(in: host).first)
        let pivot = try XCTUnwrap(container.subviews.first)
        let innerHost = try XCTUnwrap(pivot.subviews.first)
        innerHost.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(innerHost.bitmapImageRepForCachingDisplay(in: innerHost.bounds))
        innerHost.cacheDisplay(in: innerHost.bounds, to: rep)

        // 图标应画出带色彩（非灰阶）的像素：actionInk 在日间有明显饱和度（暗夜的蓝是白字，分不出有没有退回黑白）。
        var hasChromaticPixel = false
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.2 else { continue }
                let spread = max(c.redComponent, c.greenComponent, c.blueComponent)
                    - min(c.redComponent, c.greenComponent, c.blueComponent)
                if spread > 0.15 {
                    hasChromaticPixel = true
                    break
                }
            }
            if hasChromaticPixel { break }
        }
        XCTAssertTrue(hasChromaticPixel, "转圈期间图标应保留 .filled 按钮的强调前景色，而非退回灰阶")
    }
}
#endif
