#if canImport(AppKit)
import AppKit

// 自上而下一遍算完的排版：给定宽度，每一层自己报高度，父视图直接摆 `frame`。
//
// 设置页这种几十行的界面，用约束的话打开时大半时间花在建约束上；和约束混着用更慢（每改一次行高整页重排）。
// 所以整页都走这里，约束只留在 `UDFittingSlot` 里面：页面里放了自己用约束排的视图时，由它隔开。

/// 高度由宽度决定的视图。
@MainActor
protocol UDManualSizing: NSView {
    func height(for width: CGFloat) -> CGFloat
    /// 里面有一项的大小变了。
    func contentSizeChanged()
}

/// 自己报 `intrinsicContentSize`、变了会通知父视图的控件，不用约束也排得对。
@MainActor
protocol UDSelfSizing: NSView {}

extension NSView {
    /// 自己的大小变了：放在直接摆位置的父视图里时，让它重排。
    func notifyManualParent() { (superview as? UDManualSizing)?.contentSizeChanged() }

    /// 把看得见的部分摆到 `rect`（文字标签的 `frame` 左右各宽 2pt，和用约束时一样按对齐矩形算）。
    /// 只在不一样时才写，免得白白触发重画。
    func place(_ rect: NSRect) {
        let target = frame(forAlignmentRect: rect)
        if frame != target { frame = target }
    }

    var isRightToLeft: Bool { userInterfaceLayoutDirection == .rightToLeft }
}

/// 直接摆位置的容器的公共部分：放进用约束排的父视图时，用 `intrinsicContentSize` 报高度。
public class UDManualView: NSView, UDManualSizing {
    private var reportedWidth: CGFloat = 0

    init() {
        super.init(frame: .zero)
        setContentHuggingPriority(.defaultHigh, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("DesignKit 控件不从 nib 加载") }

    func height(for width: CGFloat) -> CGFloat { 0 }

    func contentSizeChanged() {
        needsLayout = true
        if translatesAutoresizingMaskIntoConstraints { notifyManualParent() } else { invalidateIntrinsicContentSize() }
    }

    public override var isFlipped: Bool { true }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(for: bounds.width > 0 ? bounds.width : .greatestFiniteMagnitude))
    }

    public override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        guard size.width != reportedWidth else { return }
        reportedWidth = size.width
        if !translatesAutoresizingMaskIntoConstraints { invalidateIntrinsicContentSize() }
    }
}

/// 竖着排的一列，每一项和自己等宽，藏起来的不占位。
public class UDStackColumn: UDManualView {
    private(set) var views: [NSView] = []
    private var items: [NSView] = []
    private var observers: [NSKeyValueObservation] = []
    private let spacing: CGFloat
    private let padding: CGFloat
    private var customSpacing: [ObjectIdentifier: CGFloat] = [:]
    /// 有一项藏起或露出之后。
    var onVisibilityChange: (() -> Void)?

    /// - Parameter padding: 最上和最下各留多少。
    public init(_ views: [NSView] = [], spacing: CGFloat = 0, padding: CGFloat = 0) {
        self.spacing = spacing
        self.padding = padding
        super.init()
        setViews(views)
    }

    public func setViews(_ views: [NSView]) {
        observers = []
        items.forEach { $0.removeFromSuperview() }
        self.views = views
        items = views.map { $0 is UDManualSizing || $0 is UDLabel ? $0 : UDFittingSlot($0, width: .fills) }
        for (view, item) in zip(views, items) {
            if item === view { view.translatesAutoresizingMaskIntoConstraints = true }
            // 系统会给窗口里的每个视图都建几条约束，没字的标签先不放进来。
            if !(view is UDLabel && view.isHidden) { addSubview(item) }
            observers.append(view.observe(\.isHidden, options: [.old, .new]) { [weak self] _, change in
                guard change.oldValue != change.newValue else { return }
                MainActor.assumeIsolated { self?.visibilityChanged() }
            })
        }
        contentSizeChanged()
    }

    private func visibilityChanged() {
        for case let label as UDLabel in views where !label.isHidden && label.superview !== self { addSubview(label) }
        contentSizeChanged()
        onVisibilityChange?()
    }

    public func setSpacing(_ spacing: CGFloat, after view: NSView) {
        customSpacing[ObjectIdentifier(view)] = spacing
        contentSizeChanged()
    }

    private func arrange(_ width: CGFloat, _ put: ((NSView, NSRect) -> Void)? = nil) -> CGFloat {
        var y = padding, gap: CGFloat = 0
        for (view, item) in zip(views, items) where !view.isHidden {
            y += gap
            let height = (item as? UDManualSizing)?.height(for: width) ?? (item as? UDLabel)?.height(for: width) ?? 0
            put?(item, NSRect(x: 0, y: y, width: width, height: height))
            y += height
            gap = customSpacing[ObjectIdentifier(view)] ?? spacing
        }
        return y + padding
    }

    override func height(for width: CGFloat) -> CGFloat { arrange(width) }

    public override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        _ = arrange(bounds.width) { $0.place($1) }
    }
}

/// 把自己用约束排的视图放进直接摆位置的容器：约束只到这一层，内容大小变了就通知外面。
final class UDFittingSlot: NSView, UDManualSizing {
    let content: NSView
    enum Width {
        /// 和槽等宽。
        case fills
        /// 能伸缩：槽有多宽用多宽，外面给它定了宽就按那个宽。
        case stretches
        /// 按自己的宽度，放不下才压缩。
        case natural
    }

    private let width: Width
    private var fillsWidth: Bool { width != .natural }
    private var known = NSSize(width: -1, height: -1)
    private var measuredWidth: CGFloat = -1
    private var minimumWidth: CGFloat?
    private var maximumWidth: CGFloat?

    init(_ content: NSView, width: Width) {
        self.content = content
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: 4_000, height: 40))
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor), content.topAnchor.constraint(equalTo: topAnchor),
            content.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
        guard fillsWidth else { return }
        let fills = content.trailingAnchor.constraint(equalTo: trailingAnchor)
        if width == .stretches { fills.priority = .init(NSLayoutConstraint.Priority.defaultLow.rawValue - 5) }
        fills.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    var fittingContentSize: NSSize {
        if known.width < 0 { known = content.fittingSize }
        return known
    }

    /// 能让到多窄：它自己写的「最好这么宽」低于行标题的抗压缩（`defaultLow`）时，先让它变窄，标题不折行。
    var minimumContentWidth: CGFloat {
        if let minimumWidth { return minimumWidth }
        let width = fittingWidth(asking: 0)
        minimumWidth = width
        return width
    }

    /// 能伸到多宽：外面给它定了宽的，就是那个宽。
    var maximumContentWidth: CGFloat {
        if let maximumWidth { return maximumWidth }
        let width = fittingWidth(asking: 4_000)
        maximumWidth = width
        return width
    }

    private func fittingWidth(asking width: CGFloat) -> CGFloat {
        let wish = content.widthAnchor.constraint(equalToConstant: width)
        wish.priority = .init(NSLayoutConstraint.Priority.defaultLow.rawValue - 5)
        wish.isActive = true
        defer { wish.isActive = false }
        return content.fittingSize.width
    }

    func height(for width: CGFloat) -> CGFloat {
        guard fillsWidth, width != measuredWidth, width < .greatestFiniteMagnitude else { return fittingContentSize.height }
        // 折行的文字要先有宽度才知道高。
        measuredWidth = width
        setFrameSize(NSSize(width: width, height: frame.height))
        layoutSubtreeIfNeeded()
        known = content.frame.size
        return known.height
    }

    func contentSizeChanged() { needsLayout = true }

    override func layout() {
        super.layout()
        let size = content.frame.size
        // 压窄时的宽不是它想要的宽。
        let isSame = fillsWidth || content.frame.width >= bounds.width - 0.5 ? size.height == known.height : size == known
        guard !isSame else { return }
        minimumWidth = nil
        maximumWidth = nil
        known = fillsWidth || content.frame.width < bounds.width - 0.5 ? size : NSSize(width: content.fittingSize.width, height: size.height)
        notifyManualParent()
    }
}
#endif
