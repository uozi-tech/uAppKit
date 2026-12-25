#if canImport(AppKit)
import AppKit
import SwiftUI

/// Core Animation 旋转承载视图：把 `pivotView` 原点放在旋转轴心 `(px, py)`，内容视图
/// 反向偏移 `(-px, -py)`，让 AppKit 固定为 `(0, 0)` 的 `layer.anchorPoint` 正好落在轴心上。
/// 内容可以是 SwiftUI 图标（`UDSpinningContainerView`）或原生图标（`UDIconButtonView`）。
class UDSpinningHostView: NSView {
    static let animationKey = "udesignkit.spin"

    let pivotView = NSView(frame: .zero)
    private let content: NSView
    private var anchor: UnitPoint = .center
    private var period: TimeInterval = 1
    private var spinStart: Date?
    private var stopAt: Date?
    private var lastSyncedSize: CGSize = .zero
    private var lastSyncedAnchor: UnitPoint?

    init(content: NSView) {
        self.content = content
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false

        pivotView.wantsLayer = true
        pivotView.clipsToBounds = false
        pivotView.layer?.masksToBounds = false

        content.wantsLayer = true
        content.clipsToBounds = false
        content.layer?.masksToBounds = false
        content.layer?.backgroundColor = nil

        pivotView.addSubview(content)
        addSubview(pivotView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("UDSpinningHostView 不从 nib 加载") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        syncPivotGeometry()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 重新入树时 CA 可能把脱离 layer tree 的动画摘掉，补挂一次。
        if window != nil, spinStart != nil, pivotView.layer?.animation(forKey: Self.animationKey) == nil {
            applyAnimation()
        }
    }

    func configure(anchor: UnitPoint, spinStart: Date, stopAt: Date?, period: TimeInterval) {
        let anchorChanged = self.anchor != anchor
        let timingChanged = self.spinStart != spinStart || self.stopAt != stopAt || self.period != period
        self.anchor = anchor
        self.period = period
        if anchorChanged {
            syncPivotGeometry()
        }
        if timingChanged {
            self.spinStart = spinStart
            self.stopAt = stopAt
            applyAnimation()
        }
    }

    func tearDown() {
        pivotView.layer?.removeAnimation(forKey: Self.animationKey)
        spinStart = nil
        stopAt = nil
    }

    private func syncPivotGeometry() {
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        guard size != lastSyncedSize || anchor != lastSyncedAnchor else { return }
        lastSyncedSize = size
        lastSyncedAnchor = anchor
        // AppKit 非翻转坐标系（y 向上）：SwiftUI 左上原点 anchor.y 映射到 (1 - anchor.y)。
        let px = size.width * anchor.x
        let py = size.height * (1 - anchor.y)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pivotView.frame = NSRect(x: px, y: py, width: size.width, height: size.height)
        content.frame = NSRect(x: -px, y: -py, width: size.width, height: size.height)
        CATransaction.commit()
    }

    private func applyAnimation() {
        guard let layer = pivotView.layer, let spinStart else { return }
        layer.removeAnimation(forKey: Self.animationKey)
        let direction: Double = -1   // AppKit 非翻转坐标系：顺时针为负角度
        let now = Date()
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.isRemovedOnCompletion = false

        if let stopAt {
            let remaining = max(stopAt.timeIntervalSince(now), 0)
            guard remaining > 0.001 else { return }
            let endAngle = direction * 2 * Double.pi
            let startAngle = endAngle - direction * (remaining / period) * 2 * Double.pi
            anim.fromValue = startAngle
            anim.toValue = endAngle
            anim.duration = remaining
            anim.repeatCount = 1
            anim.fillMode = .forwards
        } else {
            let elapsed = max(now.timeIntervalSince(spinStart), 0)
            let fraction = (elapsed / period).truncatingRemainder(dividingBy: 1)
            let startAngle = direction * fraction * 2 * Double.pi
            anim.fromValue = startAngle
            anim.toValue = startAngle + direction * 2 * Double.pi
            anim.duration = period
            anim.repeatCount = .infinity
        }
        layer.add(anim, forKey: Self.animationKey)
    }
}
#endif
