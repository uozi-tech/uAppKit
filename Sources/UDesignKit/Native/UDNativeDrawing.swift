#if canImport(AppKit)
import AppKit
import SwiftUI

/// 原生控件共用的绘制原语。都按翻转坐标系（左上原点）画，只在 `draw(_:)` 里调用。
@MainActor
package enum UDNativeDrawing {
    /// 与 SwiftUI `RoundedRectangle(style: .continuous)` 同一条曲线。
    package static func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
        Path(roundedRect: rect, cornerRadius: radius, style: .continuous).cgPath
    }

    package static func fill(_ path: CGPath, _ color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.addPath(path)
        context.setFillColor(color.cgColor)
        context.fillPath()
    }

    package static func stroke(_ path: CGPath, _ color: NSColor, width: CGFloat) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.addPath(path)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        context.strokePath()
    }

    /// 外层 `withOpacity` 累计的不透明度；`CGContext.setAlpha` 是覆盖不是叠乘，得自己记。
    private static var inheritedOpacity: CGFloat = 1

    /// 降透明画一组东西，可嵌套。和 SwiftUI `.opacity` 一样逐个图形生效：
    /// 禁用开关的旋钮会透出下面的轨道色，不是整组压平后再变淡。
    static func withOpacity(_ opacity: CGFloat, _ body: () -> Void) {
        guard opacity > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        let outer = inheritedOpacity
        inheritedOpacity = outer * min(opacity, 1)
        context.saveGState()
        context.setAlpha(inheritedOpacity)
        body()
        context.restoreGState()
        inheritedOpacity = outer
    }

    /// 白色圆旋钮，阴影同 SwiftUI 版的 `knobShadow()`：贴边一圈 + 四周柔光。
    static func knob(_ rect: CGRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // 影子画两遍，旋钮本身不能跟着叠两遍透明度。
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { context.endTransparencyLayer() }
        // CG 的 blur 约为 SwiftUI `shadow(radius:)` 的两倍。
        for (alpha, radius) in [(0.12, 3.0), (0.14, 0.5)] {
            context.saveGState()
            context.setShadow(offset: .zero, blur: radius * 2, color: NSColor.black.withAlphaComponent(alpha).cgColor)
            context.setFillColor(.white)
            context.fillEllipse(in: rect)
            context.restoreGState()
        }
    }

    // MARK: - 图标

    /// 符号按排版框占的尺寸，与 `Image(systemName:)` 一致。
    package static func symbolSize(_ name: String, size: CGFloat, weight: Font.Weight) -> CGSize {
        guard let image = USymbolMetrics.image(name, weight: weight) else { return .zero }
        let scale = size / USymbolMetrics.referenceSize
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    /// 按排版框居中画（与文字同行的图标）。
    package static func symbol(_ name: String, size: CGFloat, weight: Font.Weight, color: NSColor, center: CGPoint) {
        guard let image = USymbolMetrics.image(name, weight: weight) else { return }
        draw(image, size: symbolSize(name, size: size, weight: weight), color: color, center: center)
    }

    /// 按墨迹居中、长边不超过 `box`（独立站着的图标，见 `USymbol`）。
    static func boxedSymbol(_ name: String, size: CGFloat, weight: Font.Weight, box: CGFloat,
                            color: NSColor, center: CGPoint) {
        guard let fit = USymbolMetrics.fitted(name, size: size, weight: weight, box: box) else { return }
        draw(fit.image, size: fit.frame, color: color, center: CGPoint(x: center.x + fit.offset.width, y: center.y + fit.offset.height))
    }

    private static func draw(_ image: NSImage, size: CGSize, color: NSColor, center: CGPoint) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                       hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
        context.setBlendMode(.sourceIn)
        context.setFillColor(color.cgColor)
        context.fill(rect.insetBy(dx: -2, dy: -2))
        context.endTransparencyLayer()
        context.restoreGState()
    }

    package static func icon(_ icon: UIconRef, size: CGFloat, color: NSColor, center: CGPoint) {
        switch icon {
        case .sf(let name):
            boxedSymbol(name, size: size, weight: .regular, box: size, color: color, center: center)
        case .glyph(let glyph):
            let box = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
            fill(UIconShape(glyph: glyph).path(in: box).cgPath, color)
        }
    }
}
#endif
