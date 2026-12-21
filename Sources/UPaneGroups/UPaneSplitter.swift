#if os(macOS)
import AppKit
import Observation
import SwiftUI
import UDesignKit

/// 两个组之间可拖动的分隔条。拖动时实时更新 `fraction`，两侧同帧重排。
///
/// 区域本身不用递归的容器视图布局（见 `UPaneGroupArea`：树摊平成矩形列表，
/// 避免分屏 / 合屏时重建整棵子树），只留这枚手柄。
///
/// 鼠标拖动、悬停追踪与缩放光标全部由原生 AppKit `NSView`（`UPaneSplitterTrackingView`）
/// 接管：无 SwiftUI `DragGesture` / `.onHover` 开销，屏幕坐标增量不受手柄自身移动干扰，
/// 快速拖动滑出 6pt 命中区时光标也不会回退成箭头。
public struct UPaneSplitter: View {
    public enum Orientation: Sendable {
        case horizontal      // 线是横的 → 上下拖
        case vertical        // 线是竖的 → 左右拖
    }

    public let orientation: Orientation
    @Binding public var fraction: Double
    public let totalLength: CGFloat
    public var minFraction: Double
    public var maxFraction: Double

    @State private var interaction = UPaneSplitterInteractionState()

    /// 辅助功能里一次「增加 / 减少」挪多少比例。
    static let accessibilityStep = 0.05

    public init(orientation: Orientation, fraction: Binding<Double>, totalLength: CGFloat,
                minFraction: Double = 0.15, maxFraction: Double = 0.85) {
        self.orientation = orientation
        self._fraction = fraction
        self.totalLength = totalLength
        self.minFraction = minFraction
        self.maxFraction = maxFraction
    }

    /// 从 `start` 拖过 `translation` 点之后的比例，夹在 `[minFraction, maxFraction]` 里。
    /// `totalLength` 为 0（区域被压没了）时不动，免得除出 NaN 写进布局树。
    nonisolated static func draggedFraction(from start: Double, translation: CGFloat, totalLength: CGFloat,
                                            minFraction: Double, maxFraction: Double) -> Double {
        guard totalLength > 0 else { return start }
        return min(max(start + Double(translation) / Double(totalLength), minFraction), maxFraction)
    }

    /// AppKit 屏幕 / 窗口坐标（Y 向上增大）下两点沿拖动轴的位移，换算成布局树方向（左→右、上→下为正）。
    nonisolated static func screenDelta(orientation: Orientation, from start: CGPoint, to current: CGPoint) -> CGFloat {
        switch orientation {
        case .vertical:
            return current.x - start.x
        case .horizontal:
            return start.y - current.y
        }
    }

    static func accessibilityName(for orientation: Orientation) -> String {
        orientation == .vertical
            ? String(localized: "调整左右分组宽度", bundle: ModuleBundle.bundle)
            : String(localized: "调整上下分组高度", bundle: ModuleBundle.bundle)
    }

    private var accessibilityName: String {
        Self.accessibilityName(for: orientation)
    }

    public var body: some View {
        UPaneSplitterTrackingBridge(
            orientation: orientation,
            minFraction: minFraction,
            maxFraction: maxFraction,
            interaction: interaction,
            readFraction: { fraction },
            readTotalLength: { totalLength },
            writeFraction: { fraction = $0 }
        )
        .overlay {
            UPaneSplitterIndicator(orientation: orientation, interaction: interaction)
        }
        .frame(
            width: orientation == .vertical ? 6 : nil,
            height: orientation == .horizontal ? 6 : nil
        )
        // 对辅助功能是一根滑杆：读得出当前占比，「增加 / 减少」按 5% 挪。以前只挂了
        // `.allowsDirectInteraction`（macOS 上什么都不做），VoiceOver 只能听到名字、调不动。
        .accessibilityRepresentation {
            Slider(value: $fraction,
                   in: minFraction...max(minFraction, maxFraction),
                   step: Self.accessibilityStep) {
                Text(accessibilityName)
            }
            .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
        }
        .accessibilityLabel(accessibilityName)
    }
}

// MARK: - 区域内分隔条（隔离 model.root 观察）

/// `UPaneGroupArea` 内部使用的分隔条：复用同一份 AppKit 追踪视图与视觉指示器，但拖动起点比例与
/// 可用总长在 `mouseDown` 时实时无观察读取，辅助功能滑杆单独观察本节点的 `UPaneSplitFractionBox`。
/// 拖动时整棵区域视图与其余分隔条零 body 重求。
struct UPaneAreaSplitter: View {
    let orientation: UPaneSplitter.Orientation
    let fractionBox: UPaneSplitFractionBox
    let minFraction: Double
    let maxFraction: Double
    let readFraction: () -> Double
    let readTotalLength: () -> CGFloat
    let writeFraction: @MainActor @Sendable (Double) -> Void

    @State private var interaction = UPaneSplitterInteractionState()

    init(orientation: UPaneSplitter.Orientation,
         fractionBox: UPaneSplitFractionBox,
         minFraction: Double = 0.15,
         maxFraction: Double = 0.85,
         readFraction: @escaping () -> Double,
         readTotalLength: @escaping () -> CGFloat,
         writeFraction: @escaping @MainActor @Sendable (Double) -> Void) {
        self.orientation = orientation
        self.fractionBox = fractionBox
        self.minFraction = minFraction
        self.maxFraction = maxFraction
        self.readFraction = readFraction
        self.readTotalLength = readTotalLength
        self.writeFraction = writeFraction
    }

    private var accessibilityName: String {
        UPaneSplitter.accessibilityName(for: orientation)
    }

    var body: some View {
        UPaneSplitterTrackingBridge(
            orientation: orientation,
            minFraction: minFraction,
            maxFraction: maxFraction,
            interaction: interaction,
            readFraction: readFraction,
            readTotalLength: readTotalLength,
            writeFraction: writeFraction
        )
        .overlay {
            UPaneSplitterIndicator(orientation: orientation, interaction: interaction)
        }
        .frame(
            width: orientation == .vertical ? 6 : nil,
            height: orientation == .horizontal ? 6 : nil
        )
        .accessibilityRepresentation {
            UPaneAreaSplitterAccessibility(
                fractionBox: fractionBox,
                minFraction: minFraction,
                maxFraction: maxFraction,
                accessibilityName: accessibilityName,
                writeFraction: writeFraction
            )
        }
        .accessibilityLabel(accessibilityName)
    }
}

/// 独立观察单条分隔条 `UPaneSplitFractionBox` 的滑杆，确保拖动期间 `UPaneAreaSplitter.body` 本身不失效。
private struct UPaneAreaSplitterAccessibility: View {
    let fractionBox: UPaneSplitFractionBox
    let minFraction: Double
    let maxFraction: Double
    let accessibilityName: String
    let writeFraction: @MainActor @Sendable (Double) -> Void

    var body: some View {
        let current = fractionBox.fraction
        Slider(
            value: Binding(get: { current }, set: writeFraction),
            in: minFraction...max(minFraction, maxFraction),
            step: UPaneSplitter.accessibilityStep
        ) {
            Text(accessibilityName)
        }
        .accessibilityValue(Text(current, format: .percent.precision(.fractionLength(0))))
    }
}

// MARK: - 悬停 / 拖动视觉态

/// 只在悬停进出与按下抬起时翻转；120Hz `mouseDragged` 期间值不变，视觉指示器零重求。
@MainActor
@Observable
final class UPaneSplitterInteractionState {
    var isHovering = false
    var isDragging = false
}

private struct UPaneSplitterIndicator: View {
    let orientation: UPaneSplitter.Orientation
    let interaction: UPaneSplitterInteractionState

    @Environment(\.uPaneGroupStyle) private var style
    @Environment(\.uPaneGroupWells) private var wellsEnabled

    var body: some View {
        let dragging = interaction.isDragging
        let hovering = interaction.isHovering
        Group {
            if style.kind == .card && wellsEnabled {
                // 凹槽模式：6pt 卡面间隙本身就是分隔，静息态什么都不画，悬停浮出 2×24 的
                // text4 把手，拖动时把手转 accent（设计稿 pane-split.jsx）。
                let long = UPaneWellMetrics.gripLength
                let thin = UPaneWellMetrics.gripThickness
                Capsule()
                    .fill(dragging ? UD.accentInk : UD.text4)
                    .frame(width: orientation == .vertical ? thin : long,
                           height: orientation == .vertical ? long : thin)
                    .opacity(dragging || hovering ? 1 : 0)
                    .animation(UDPaneDividerHighlight.animation, value: dragging || hovering)
            } else {
                // 静息态画 1px UD.border 实线分隔；悬停 / 拖动时淡入一条 3px 的浅 accent（1px 太细、
                // 看不出能拖）。粗线只画在 overlay 里，布局仍按 1px 算，两侧分组不会跟着挤动。
                Rectangle()
                    .fill(UD.border)
                    .frame(
                        width: orientation == .vertical ? 1 : nil,
                        height: orientation == .horizontal ? 1 : nil
                    )
                    .overlay {
                        UDPaneDividerHighlight(orientation == .vertical ? .vertical : .horizontal,
                                               active: dragging || hovering)
                    }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - AppKit 拖拽 / 悬停 / 光标视图

/// 原生 AppKit 分隔条命中与追踪层：处理 `mouseDown/Dragged/Up`、`NSTrackingArea` 与 `NSCursor`。
final class UPaneSplitterTrackingView: NSView {
    struct DragSession {
        let startScreenPoint: CGPoint
        let startFraction: Double
        let totalLength: CGFloat
        var lastWrittenFraction: Double
    }

    var orientation: UPaneSplitter.Orientation = .vertical {
        didSet {
            if orientation != oldValue {
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    var minFraction: Double = 0.15
    var maxFraction: Double = 0.85
    var interaction: UPaneSplitterInteractionState?
    var readFraction: () -> Double = { 0.5 }
    var readTotalLength: () -> CGFloat = { 0 }
    var writeFraction: (Double) -> Void = { _ in }

    private var trackingArea: NSTrackingArea?
    private(set) var dragSession: DragSession?
    private var cursorPushed = false
    private nonisolated(unsafe) var resignObserver: NSObjectProtocol?

    deinit {
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
    }

    var isDragging: Bool { dragSession != nil }

    private var resizeCursor: NSCursor {
        orientation == .vertical ? .resizeLeftRight : .resizeUpDown
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 辅助功能由 SwiftUI 侧的 `.accessibilityRepresentation` 滑杆承担，底层追踪视图不额外暴露节点。
    override func isAccessibilityElement() -> Bool { false }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: resizeCursor)
    }

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func cursorUpdate(with event: NSEvent) {
        resizeCursor.set()
    }

    override func mouseEntered(with event: NSEvent) {
        setHovering(true)
        if !isDragging {
            resizeCursor.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        setHovering(false)
    }

    override func mouseDown(with event: NSEvent) {
        let startFraction = readFraction()
        let totalLength = readTotalLength()
        let startPoint = screenPoint(for: event)
        dragSession = DragSession(
            startScreenPoint: startPoint,
            startFraction: startFraction,
            totalLength: totalLength,
            lastWrittenFraction: startFraction
        )
        setDragging(true)
        if !cursorPushed {
            resizeCursor.push()
            cursorPushed = true
        }
        installResignObserver()
    }

    override func mouseDragged(with event: NSEvent) {
        guard var session = dragSession else { return }
        let delta = UPaneSplitter.screenDelta(
            orientation: orientation,
            from: session.startScreenPoint,
            to: screenPoint(for: event)
        )
        let next = UPaneSplitter.draggedFraction(
            from: session.startFraction,
            translation: delta,
            totalLength: session.totalLength,
            minFraction: minFraction,
            maxFraction: maxFraction
        )
        guard next != session.lastWrittenFraction else { return }
        session.lastWrittenFraction = next
        dragSession = session
        writeFraction(next)
    }

    override func mouseUp(with event: NSEvent) {
        endDrag(event: event)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cleanup()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func cleanup() {
        endDrag(event: nil, allowHover: false)
        setHovering(false)
    }

    private func endDrag(event: NSEvent?, allowHover: Bool = true) {
        removeResignObserver()
        let wasDragging = dragSession != nil
        dragSession = nil
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
        if wasDragging {
            setDragging(false)
            let inside = allowHover && isPointerInside(event: event)
            setHovering(inside)
            if inside {
                resizeCursor.set()
            } else {
                NSCursor.arrow.set()
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    private func isPointerInside(event: NSEvent?) -> Bool {
        if let event {
            let local = convert(event.locationInWindow, from: nil)
            return bounds.contains(local)
        }
        if let window {
            let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            return bounds.contains(local)
        }
        return false
    }

    private func screenPoint(for event: NSEvent) -> CGPoint {
        if let window = event.window ?? self.window {
            return window.convertPoint(toScreen: event.locationInWindow)
        }
        return event.locationInWindow
    }

    private func setHovering(_ value: Bool) {
        guard let interaction, interaction.isHovering != value else { return }
        interaction.isHovering = value
    }

    private func setDragging(_ value: Bool) {
        guard let interaction, interaction.isDragging != value else { return }
        interaction.isDragging = value
    }

    private func installResignObserver() {
        removeResignObserver()
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cleanup()
            }
        }
    }

    private func removeResignObserver() {
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }
}

private struct UPaneSplitterTrackingBridge: NSViewRepresentable {
    let orientation: UPaneSplitter.Orientation
    let minFraction: Double
    let maxFraction: Double
    let interaction: UPaneSplitterInteractionState
    let readFraction: () -> Double
    let readTotalLength: () -> CGFloat
    let writeFraction: (Double) -> Void

    func makeNSView(context: Context) -> UPaneSplitterTrackingView {
        let view = UPaneSplitterTrackingView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: UPaneSplitterTrackingView, context: Context) {
        configure(nsView)
    }

    static func dismantleNSView(_ nsView: UPaneSplitterTrackingView, coordinator: ()) {
        nsView.cleanup()
    }

    private func configure(_ view: UPaneSplitterTrackingView) {
        view.orientation = orientation
        view.minFraction = minFraction
        view.maxFraction = maxFraction
        view.interaction = interaction
        view.readFraction = readFraction
        view.readTotalLength = readTotalLength
        view.writeFraction = writeFraction
    }
}
#endif
