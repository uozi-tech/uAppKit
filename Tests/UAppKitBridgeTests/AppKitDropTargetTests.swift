#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import UAppKitBridge

/// AppKit 落点层（`.appKitDrop`）：SwiftUI 的 `.onDrop` 收下之后要多等约 300ms 才结束拖动会话，所以 App 里的
/// 落点都换成了它（见 `AppKitDropTarget.swift`）。系统的拖动会话测不了（测试宿主发不了鼠标事件），这里核落点那一侧：
/// - 路由和 `.onDrop` 一样：按位置挑最靠前的落点（里层的在上、垫在内容背后、盖在上面的普通 NSView 挡不住），
///   类型对不上也在这个落点里被拒，不漏给外层；
/// - 回调的时机和 `DropDelegate` 一样；
/// - 交出去的 `NSItemProvider` 三种取法都能取到文件 URL。
@MainActor
final class AppKitDropTargetTests: XCTestCase {
    private var pasteboards: [NSPasteboard] = []

    override func tearDown() async throws {
        pasteboards.forEach { $0.releaseGlobally() }
        pasteboards = []
        try await super.tearDown()
    }

    private func pasteboard(_ objects: [any NSPasteboardWriting]) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("AppKitDropTargetTests-\(UUID().uuidString)"))
        pasteboards.append(pasteboard)
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects(objects))
        return pasteboard
    }

    private func textPasteboard(_ text: String = "payload") -> NSPasteboard {
        pasteboard([text as NSString])
    }

    private func host<V: View>(_ view: V, size: NSSize = NSSize(width: 300, height: 300)) -> (NSWindow, NSView) {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        return (window, host)
    }

    /// 窗口坐标里，落点 `layer` 内（左上为原点、y 向下）的 `point`。
    private func windowPoint(_ point: CGPoint, in layer: NSView) -> NSPoint {
        layer.convert(point, to: nil)
    }

    // MARK: 拖放信息

    func testFileURLProvidersLoadTheResolvedPathEveryWay() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        try Data("Host a\n".utf8).write(to: file)
        // Finder 往拖拽板上写的是文件引用（`file:///.file/id=…`）：交出去的要是路径。
        let reference = try XCTUnwrap((file as NSURL).fileReferenceURL())
        let info = AppKitDropInfo(location: .zero, pasteboard: pasteboard([reference as NSURL]))

        XCTAssertTrue(info.hasItemsConforming(to: [.fileURL]))
        XCTAssertTrue(info.hasItemsConforming(to: [.url]))
        XCTAssertFalse(info.hasItemsConforming(to: [.plainText]))
        XCTAssertEqual(info.fileURLs().map(\.standardizedFileURL.path), [file.standardizedFileURL.path])

        let providers = info.itemProviders(for: [.fileURL])
        XCTAssertEqual(providers.count, 1)
        let provider = try XCTUnwrap(providers.first)
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        XCTAssertTrue(info.itemProviders(for: [.plainText]).isEmpty)

        let viaData: URL? = await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                continuation.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
            }
        }
        let viaItem: URL? = await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                continuation.resume(returning: url)
            }
        }
        let viaObject: URL? = await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
        for (way, url) in [("loadDataRepresentation", viaData), ("loadItem", viaItem), ("loadObject", viaObject)] {
            XCTAssertEqual(url?.standardizedFileURL.path, file.standardizedFileURL.path, way)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url?.path ?? ""), "\(way) 交出的不是能直接用的路径")
        }
    }

    func testProvidersCarryOnlyTheRequestedTypesOfEachItem() async throws {
        let info = AppKitDropInfo(location: .zero, pasteboard: pasteboard(["one" as NSString, "two" as NSString]))
        XCTAssertTrue(info.hasItemsConforming(to: [.text]), "UTF-8 文本按继承关系算 public.text")
        let providers = info.itemProviders(for: [.text])
        XCTAssertEqual(providers.count, 2, "每个条目一个 provider")
        var strings: [String] = []
        for provider in providers {
            let data: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            strings.append(data.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        }
        XCTAssertEqual(strings, ["one", "two"])
        XCTAssertTrue(info.itemProviders(for: [.fileURL]).isEmpty)
        XCTAssertTrue(info.fileURLs().isEmpty)
    }

    // MARK: 回调

    private final class Recorder: AppKitDropDelegate {
        var events: [String] = []
        var locations: [CGPoint] = []
        var valid = true
        var proposal: NSDragOperation? = .move
        var performResult = true

        func validateDrop(info: AppKitDropInfo) -> Bool { valid }
        func dropEntered(info: AppKitDropInfo) { events.append("entered"); locations.append(info.location) }
        func dropUpdated(info: AppKitDropInfo) -> NSDragOperation? {
            events.append("updated")
            locations.append(info.location)
            return proposal
        }
        func dropExited(info: AppKitDropInfo) { events.append("exited") }
        func performDrop(info: AppKitDropInfo) -> Bool {
            events.append("perform")
            locations.append(info.location)
            return performResult
        }
    }

    func testCallbacksFollowTheDropDelegateSequence() throws {
        let recorder = Recorder()
        let (window, hostView) = host(
            VStack(spacing: 0) {
                Color.clear.frame(height: 100)
                Color.blue.frame(width: 200, height: 120)
                    .appKitDrop(of: [.plainText], delegate: recorder)
                Spacer()
            }.frame(width: 300, height: 300))
        defer { window.contentView = nil }

        XCTAssertEqual(AppKitDropProbe.swiftUIDropTargetCount(in: hostView), 0)
        let layer = try XCTUnwrap(AppKitDropProbe.dropLayers(in: hostView).first)
        XCTAssertEqual(layer.bounds.size, CGSize(width: 200, height: 120), "落点和挂它的内容一样大")
        XCTAssertNil(layer.hitTest(NSPoint(x: 10, y: 10)), "点击穿过落点")
        XCTAssertEqual(layer.acceptedTypes, [.plainText])

        let text = textPasteboard()
        func info(_ point: CGPoint) -> AppKitDropProbe.DraggingInfo {
            AppKitDropProbe.DraggingInfo(window: window, location: windowPoint(point, in: layer), pasteboard: text)
        }
        XCTAssertEqual(layer.draggingEntered(info(CGPoint(x: 20, y: 30))), .move)
        XCTAssertEqual(layer.draggingUpdated(info(CGPoint(x: 25, y: 35))), .move)
        XCTAssertEqual(recorder.events, ["entered", "updated", "updated"])
        XCTAssertEqual(recorder.locations.first?.x ?? 0, 20, accuracy: 0.01)
        XCTAssertEqual(recorder.locations.first?.y ?? 0, 30, accuracy: 0.01, "位置是落点自己的坐标，y 自顶部向下")

        // 不认了算离开，又认了再算进入。
        recorder.valid = false
        XCTAssertEqual(layer.draggingUpdated(info(CGPoint(x: 30, y: 40))), [])
        recorder.valid = true
        recorder.proposal = nil
        XCTAssertEqual(layer.draggingUpdated(info(CGPoint(x: 30, y: 40))), .copy, "dropUpdated 给 nil 用默认的 .copy")
        XCTAssertEqual(recorder.events, ["entered", "updated", "updated", "exited", "entered", "updated"])

        recorder.events = []
        recorder.locations = []
        XCTAssertTrue(layer.performDragOperation(info(CGPoint(x: 50, y: 60))))
        (layer as NSDraggingDestination).draggingEnded?(info(CGPoint(x: 50, y: 60)))
        XCTAssertEqual(recorder.events, ["perform"], "松手之后不再报离开")
        XCTAssertEqual(recorder.locations.first?.y ?? 0, 60, accuracy: 0.01)

        // 拖拽板上没有 `of:` 的类型：不进入、不接。
        recorder.events = []
        let files = pasteboard([URL(fileURLWithPath: NSTemporaryDirectory()) as NSURL])
        let fileInfo = AppKitDropProbe.DraggingInfo(window: window, location: windowPoint(CGPoint(x: 20, y: 20), in: layer),
                                                    pasteboard: files)
        XCTAssertEqual(layer.draggingEntered(fileInfo), [])
        XCTAssertFalse(layer.performDragOperation(fileInfo))
        XCTAssertEqual(recorder.events, [])

        // 进入之后拖动被取消：离开。
        _ = layer.draggingEntered(info(CGPoint(x: 20, y: 20)))
        layer.draggingExited(info(CGPoint(x: 20, y: 20)))
        XCTAssertEqual(recorder.events, ["entered", "updated", "exited"])
    }

    func testIsTargetedFlipsWhileOverAndPerformGetsTheProviders() throws {
        final class Box { var targeted = false; var received: [NSItemProvider] = [] }
        let box = Box()
        let binding = Binding(get: { box.targeted }, set: { box.targeted = $0 })
        let (window, hostView) = host(
            Color.blue.frame(width: 200, height: 200)
                .appKitDrop(of: [.text], isTargeted: binding) { providers in
                    box.received = providers
                    return true
                })
        defer { window.contentView = nil }
        let layer = try XCTUnwrap(AppKitDropProbe.dropLayers(in: hostView).first)
        let at = windowPoint(CGPoint(x: 100, y: 100), in: layer)

        let outcome = try XCTUnwrap(AppKitDropProbe.drop(in: window, at: at, pasteboard: textPasteboard(),
                                                         expecting: layer))
        XCTAssertEqual(outcome, .init(operation: .copy, accepted: true), "和 `.onDrop(of:isTargeted:perform:)` 一样默认 .copy")
        XCTAssertEqual(box.received.count, 1)
        XCTAssertFalse(box.targeted, "松手后不再高亮")

        let info = AppKitDropProbe.DraggingInfo(window: window, location: at, pasteboard: textPasteboard())
        _ = layer.draggingEntered(info)
        XCTAssertTrue(box.targeted, "悬在上面时高亮")
        layer.draggingExited(info)
        XCTAssertFalse(box.targeted)
    }

    // MARK: 路由

    /// 盖在内容上面、自己接点击的普通 NSView（像各列表的点击层、拖拽源）。
    private final class ClickCatcher: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    }

    private struct ClickCatcherView: NSViewRepresentable {
        func makeNSView(context: Context) -> ClickCatcher { ClickCatcher() }
        func updateNSView(_ nsView: ClickCatcher, context: Context) {}
    }

    private struct Counter: AppKitDropDelegate {
        let name: String
        let log: (String) -> Void
        func dropUpdated(info: AppKitDropInfo) -> NSDragOperation? { .move }
        func performDrop(info: AppKitDropInfo) -> Bool {
            log(name)
            return true
        }
    }

    func testRoutingMatchesOnDropInnerLayerWinsAndForeignTypesDoNotLeakOut() throws {
        var performed: [String] = []
        let log: (String) -> Void = { performed.append($0) }
        let (window, hostView) = host(
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Color.green.frame(width: 100, height: 40)
                        .appKitDrop(of: [.plainText], delegate: Counter(name: "inner", log: log))
                    Spacer()
                }
                Color.red.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(ClickCatcherView())
            }
            .frame(width: 300, height: 300)
            .appKitDrop(of: [.plainText, .fileURL], delegate: Counter(name: "outer", log: log)))
        defer { window.contentView = nil }

        XCTAssertEqual(AppKitDropProbe.swiftUIDropTargetCount(in: hostView), 0)
        let layers = AppKitDropProbe.dropLayers(in: hostView)
        XCTAssertEqual(layers.count, 2)
        let outer = try XCTUnwrap(layers.first { $0.acceptedTypes.count == 2 })
        let inner = try XCTUnwrap(layers.first { $0.acceptedTypes.count == 1 })
        XCTAssertTrue(layers.firstIndex(of: outer)! < layers.firstIndex(of: inner)!, "里层的落点盖在外层的上面")

        let overInner = windowPoint(CGPoint(x: 50, y: 20), in: outer)
        let overClickCatcher = windowPoint(CGPoint(x: 150, y: 200), in: outer)
        let text = textPasteboard()
        XCTAssertTrue(AppKitDropProbe.destination(in: window, at: overInner, pasteboard: text) === inner)
        XCTAssertTrue(AppKitDropProbe.destination(in: window, at: overClickCatcher, pasteboard: text) === outer,
                      "盖在上面接点击的 NSView 挡不住垫在背后的落点")

        XCTAssertEqual(AppKitDropProbe.drop(in: window, at: overInner, pasteboard: text)?.accepted, true)
        XCTAssertEqual(performed, ["inner"])

        // 文件拖到只收文本的里层落点上：和 `.onDrop` 一样由它拒，不漏给收文件的外层。
        let files = pasteboard([URL(fileURLWithPath: NSTemporaryDirectory()) as NSURL])
        XCTAssertTrue(AppKitDropProbe.destination(in: window, at: overInner, pasteboard: files) === inner)
        XCTAssertEqual(AppKitDropProbe.drop(in: window, at: overInner, pasteboard: files),
                       .init(operation: [], accepted: false))
        XCTAssertEqual(AppKitDropProbe.drop(in: window, at: overClickCatcher, pasteboard: files)?.accepted, true)
        XCTAssertEqual(performed, ["inner", "outer"])
    }
}
#endif
