// 测试用（只在 debug 配置下编译）：照系统的路由找拖放落点、把一次拖放按系统的顺序调一遍。
// 测试宿主没有发鼠标事件的权限，系统的拖动会话驱动不了；落点那一侧却能这样完整地测。
#if os(macOS) && DEBUG

import AppKit

@MainActor
public enum AppKitDropProbe {
    /// 系统交给落点的拖动信息：只带窗口、位置（窗口坐标）和拖拽板。
    public final class DraggingInfo: NSObject, NSDraggingInfo {
        public let draggingDestinationWindow: NSWindow?
        public let draggingSourceOperationMask: NSDragOperation
        public let draggingLocation: NSPoint
        public var draggedImageLocation: NSPoint { draggingLocation }
        public let draggedImage: NSImage? = nil
        public let draggingPasteboard: NSPasteboard
        public let draggingSource: Any? = nil
        public let draggingSequenceNumber = 1
        public var draggingFormation: NSDraggingFormation = .default
        public var animatesToDestination = false
        public var numberOfValidItemsForDrop = 1
        public let springLoadingHighlight: NSSpringLoadingHighlight = .none

        @MainActor
        public init(window: NSWindow, location: NSPoint, pasteboard: NSPasteboard,
                    sourceOperationMask: NSDragOperation = .every) {
            draggingDestinationWindow = window
            draggingLocation = location
            draggingPasteboard = pasteboard
            draggingSourceOperationMask = sourceOperationMask
        }

        public func slideDraggedImage(to screenPoint: NSPoint) {}
        public func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
                                           classes classArray: [AnyClass],
                                           searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                           using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        public func resetSpringLoading() {}
    }

    /// 拖动到窗口的 `location`（窗口坐标）时，系统把它交给哪个视图。走的是 AppKit 自己找落点的那一步
    /// （`NSWindow` 的私有方法 `_findDragTargetFrom:`）：按位置挑最靠前的、登记了对得上的拖放类型的视图，
    /// 不看 `hitTest`。
    public static func destination(in window: NSWindow, at location: NSPoint, pasteboard: NSPasteboard) -> NSView? {
        let selector = NSSelectorFromString("_findDragTargetFrom:")
        guard window.responds(to: selector) else { return nil }
        let info = DraggingInfo(window: window, location: location, pasteboard: pasteboard)
        return window.perform(selector, with: info)?.takeUnretainedValue() as? NSView
    }

    /// SwiftUI 的 `.onDrop` / `.dropDestination` 垫的落点视图（`_PlatformDraggingDestinationView`）有几个。
    public static func swiftUIDropTargetCount(in view: NSView) -> Int {
        (String(describing: type(of: view)).contains("DraggingDestinationView") ? 1 : 0)
            + view.subviews.map(swiftUIDropTargetCount).reduce(0, +)
    }

    /// 子树里的 AppKit 落点层（`.appKitDrop`），按绘制顺序（后面的盖在前面的上面）。
    public static func dropLayers(in view: NSView) -> [AppKitDropLayerView] {
        view.subviews.flatMap { sub -> [AppKitDropLayerView] in
            if let layer = sub as? AppKitDropLayerView { return [layer] }
            return dropLayers(in: sub)
        }
    }

    /// 一次拖放的结果。
    public struct Outcome: Equatable {
        /// 悬在落点上时落点给的操作（`[]` = 不接）。
        public let operation: NSDragOperation
        /// 松手时落点接没接。
        public let accepted: Bool
    }

    /// 把一次拖到窗口 `location`、在那里松手的拖放交给系统会挑的那个落点，按系统的顺序调它的回调：
    /// `draggingEntered` → `draggingUpdated` → （接的话）`prepareForDragOperation` → `performDragOperation`
    /// → `draggingEnded`。落点不是 `expected`（给了的话）时不调，返回 nil。
    @discardableResult
    public static func drop(in window: NSWindow, at location: NSPoint, pasteboard: NSPasteboard,
                            expecting expected: NSView? = nil) -> Outcome? {
        guard let target = destination(in: window, at: location, pasteboard: pasteboard),
              expected.map({ $0 === target }) ?? true else { return nil }
        let info = DraggingInfo(window: window, location: location, pasteboard: pasteboard)
        _ = target.draggingEntered(info)
        let operation = target.draggingUpdated(info)
        var accepted = false
        if !operation.isEmpty, target.prepareForDragOperation(info) {
            accepted = target.performDragOperation(info)
            if accepted { (target as NSDraggingDestination).concludeDragOperation?(info) }
        }
        (target as NSDraggingDestination).draggingEnded?(info)
        return Outcome(operation: operation, accepted: accepted)
    }
}

#endif
