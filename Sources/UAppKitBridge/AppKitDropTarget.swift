// macOS 专用：同 `DragSourceProbe.swift`，整份文件用平台条件包住。
#if os(macOS)

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 为什么不用 SwiftUI 的 `.onDrop`

/// SwiftUI 的 `.onDrop` / `.dropDestination` 在 macOS 上收下拖放之后，要再过约 300ms 才让系统结束拖动会话：
/// 这段时间跟着光标的卡片停在原地、界面也不重画，看着就是「松手之后迟迟没反应」。主线程那 300ms 是空的，
/// 慢的是 SwiftUI 落点自己（2026-12 macOS 27.2 独立探针真鼠标实测：`.onDrop` 从落下到会话结束 303ms，
/// AppKit 的 `NSView` 落点 1ms；垫在 SwiftUI 内容背后、`hitTest` 返回 nil 的 AppKit 层同样 1ms）。
///
/// 这里换成 AppKit 的落点：在内容背后垫一层 `AppKitDropLayerView`（`.background`），点击照常穿过
/// （`hitTest` 返回 nil），系统找拖放落点不看 `hitTest`，照样送到这一层。接口照搬 `DropDelegate`，
/// 原来的代理把 `DropInfo` 换成 `AppKitDropInfo`、`DropProposal` 换成 `NSDragOperation` 就能用。
///
/// **路由和 `.onDrop` 一样**：SwiftUI 给每个 `.onDrop` 垫的 `_PlatformDraggingDestinationView` 也在内容背后、
/// 按视图树的先后排（里层的在上），登记的拖放类型是 `public.data` / `public.item`——也就是说系统按位置挑
/// 最靠前的那一个落点，不管 `of:` 写了什么类型，类型对不上就在那个落点里被拒，不会漏给外层的落点。
/// 这一层登记同样两个类型、再按 `of:` 过滤，所以哪个落点接、接不接都和以前一致。
///
/// 和 `.onDrop` 不同的一处：代理随 `body` 刷新（`updateNSView` 换成新值），不会停在挂上去那一刻。

// MARK: - 拖放信息

/// 交给落点代理的拖放信息，对应 SwiftUI 的 `DropInfo`。`location` 是落点视图（也就是挂 `.appKitDrop` 的那个视图）
/// 自己的坐标，原点在左上、y 向下，与 `DropInfo.location` 同向。
public struct AppKitDropInfo {
    public let location: CGPoint
    public let pasteboard: NSPasteboard

    public init(location: CGPoint, pasteboard: NSPasteboard) {
        self.location = location
        self.pasteboard = pasteboard
    }

    /// 拖拽板上有没有符合其中任一类型的条目（按 UTType 的继承关系算，同 `DropInfo.hasItemsConforming(to:)`）。
    public func hasItemsConforming(to types: [UTType]) -> Bool {
        (pasteboard.types ?? []).contains { Self.conforms($0, to: types) }
    }

    /// 拖拽板上符合其中任一类型的条目，每个条目一个 `NSItemProvider`，同 `DropInfo.itemProviders(for:)`。
    ///
    /// 数据在调用时就从拖拽板读出来（拖动会话结束后拖拽板就换内容了），所以要在 `performDrop` 里当场调。
    /// 文件 URL 交出去的是解析过的路径 URL（Finder 写的是 `file:///.file/id=…` 这种文件引用），
    /// `loadDataRepresentation` / `loadItem` / `loadObject(ofClass: URL.self)` 三种取法都认。
    public func itemProviders(for types: [UTType]) -> [NSItemProvider] {
        if types.contains(where: { UTType.fileURL.conforms(to: $0) }) {
            // 照文档的读法过一遍文件 URL：沙盒在这一步把拖进来的文件的访问权交给本进程。
            _ = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        }
        return (pasteboard.pasteboardItems ?? []).compactMap { item in
            let provider = NSItemProvider()
            var registered = false
            for type in item.types where Self.conforms(type, to: types) {
                guard let data = Self.data(of: item, type: type) else { continue }
                provider.registerDataRepresentation(forTypeIdentifier: type.rawValue, visibility: .all) { completion in
                    completion(data, nil)
                    return nil
                }
                registered = true
            }
            return registered ? provider : nil
        }
    }

    /// 拖拽板上的文件 URL（解析成路径 URL）。
    public func fileURLs() -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .map(Self.resolved)
    }

    private static func conforms(_ type: NSPasteboard.PasteboardType, to types: [UTType]) -> Bool {
        guard let uti = UTType(type.rawValue) else { return false }
        return types.contains { uti.conforms(to: $0) }
    }

    private static func data(of item: NSPasteboardItem, type: NSPasteboard.PasteboardType) -> Data? {
        guard type == .fileURL else { return item.data(forType: type) }
        guard let string = item.string(forType: .fileURL), let url = URL(string: string) else { return nil }
        return resolved(url).dataRepresentation
    }

    private static func resolved(_ url: URL) -> URL {
        (url as NSURL).isFileReferenceURL() ? ((url as NSURL).filePathURL ?? url) : url
    }
}

// MARK: - 落点代理

/// 对应 SwiftUI 的 `DropDelegate`，回调的时机也一样：
/// - 拖动进入落点、而且拖拽板上有 `of:` 的类型、`validateDrop` 也认：`dropEntered`，接着 `dropUpdated`；
/// - 在落点上移动（光标不动时系统也定期报）：`dropUpdated`，返回 nil 用默认的 `.copy`；
///   中途 `validateDrop` 不认了算离开（`dropExited`），又认了再算进入；
/// - 离开、拖动取消：`dropExited`；
/// - 松手：`performDrop`（之后不再报 `dropExited`）。
@MainActor
public protocol AppKitDropDelegate {
    func validateDrop(info: AppKitDropInfo) -> Bool
    func dropEntered(info: AppKitDropInfo)
    func dropUpdated(info: AppKitDropInfo) -> NSDragOperation?
    func dropExited(info: AppKitDropInfo)
    func performDrop(info: AppKitDropInfo) -> Bool
}

public extension AppKitDropDelegate {
    func validateDrop(info: AppKitDropInfo) -> Bool { true }
    func dropEntered(info: AppKitDropInfo) {}
    func dropUpdated(info: AppKitDropInfo) -> NSDragOperation? { nil }
    func dropExited(info: AppKitDropInfo) {}
}

// MARK: - 修饰符

public extension View {
    /// AppKit 落点版的 `.onDrop(of:delegate:)`。见本文件开头：松手后不再多等 300ms。
    func appKitDrop(of types: [UTType], delegate: some AppKitDropDelegate) -> some View {
        background(AppKitDropLayer(types: types, delegate: delegate))
    }

    /// AppKit 落点版的 `.onDrop(of:isTargeted:perform:)`：悬在上面时 `isTargeted` 为 true，
    /// 松手时把 `types` 对应的条目交给 `perform`。
    func appKitDrop(of types: [UTType], isTargeted: Binding<Bool>?,
                    perform: @escaping ([NSItemProvider]) -> Bool) -> some View {
        appKitDrop(of: types, delegate: AppKitProvidersDropDelegate(types: types, isTargeted: isTargeted,
                                                                     perform: perform))
    }
}

/// `appKitDrop(of:isTargeted:perform:)` 的代理。
struct AppKitProvidersDropDelegate: AppKitDropDelegate {
    let types: [UTType]
    let isTargeted: Binding<Bool>?
    let perform: ([NSItemProvider]) -> Bool

    func dropEntered(info: AppKitDropInfo) { isTargeted?.wrappedValue = true }

    func dropExited(info: AppKitDropInfo) { isTargeted?.wrappedValue = false }

    func performDrop(info: AppKitDropInfo) -> Bool {
        isTargeted?.wrappedValue = false
        return perform(info.itemProviders(for: types))
    }
}

struct AppKitDropLayer<Delegate: AppKitDropDelegate>: NSViewRepresentable {
    let types: [UTType]
    let delegate: Delegate

    func makeNSView(context: Context) -> AppKitDropLayerView {
        let view = AppKitDropLayerView()
        view.acceptedTypes = types
        view.delegate = delegate
        return view
    }

    func updateNSView(_ nsView: AppKitDropLayerView, context: Context) {
        nsView.acceptedTypes = types
        nsView.delegate = delegate
    }
}

/// 垫在内容背后、和内容一样大的落点。点击照常穿过（`hitTest` 返回 nil），拖放照样送到这里。
public final class AppKitDropLayerView: NSView {
    /// SwiftUI 落点登记的那两个类型：任何拖动都按位置挑落点，类型由 `acceptedTypes` 过滤（见本文件开头）。
    public static let registeredTypes: [NSPasteboard.PasteboardType] = [
        NSPasteboard.PasteboardType(UTType.data.identifier),
        NSPasteboard.PasteboardType(UTType.item.identifier),
    ]

    /// `of:` 给的类型。
    public internal(set) var acceptedTypes: [UTType] = []
    var delegate: (any AppKitDropDelegate)?
    /// 进入过、还没离开或松手。
    private var isInside = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(Self.registeredTypes)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 与 `DropInfo.location` 同向：y 自顶部向下。
    override public var isFlipped: Bool { true }

    override public func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func info(_ sender: (any NSDraggingInfo)?) -> AppKitDropInfo {
        AppKitDropInfo(location: sender.map { convert($0.draggingLocation, from: nil) } ?? .zero,
                       pasteboard: sender?.draggingPasteboard ?? NSPasteboard(name: .drag))
    }

    private func accepts(_ info: AppKitDropInfo, delegate: any AppKitDropDelegate) -> Bool {
        info.hasItemsConforming(to: acceptedTypes) && delegate.validateDrop(info: info)
    }

    private func track(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let delegate else { return [] }
        let info = info(sender)
        guard accepts(info, delegate: delegate) else {
            leave(info)
            return []
        }
        if !isInside {
            isInside = true
            delegate.dropEntered(info: info)
        }
        return delegate.dropUpdated(info: info) ?? .copy
    }

    private func leave(_ info: AppKitDropInfo) {
        guard isInside else { return }
        isInside = false
        delegate?.dropExited(info: info)
    }

    override public func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }

    override public func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }

    override public func draggingExited(_ sender: (any NSDraggingInfo)?) { leave(info(sender)) }

    override public func draggingEnded(_ sender: any NSDraggingInfo) { leave(info(sender)) }

    override public func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let info = info(sender)
        guard let delegate, accepts(info, delegate: delegate) else {
            leave(info)
            return false
        }
        isInside = false
        return delegate.performDrop(info: info)
    }
}

#endif
