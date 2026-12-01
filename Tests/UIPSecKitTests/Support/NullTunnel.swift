import Foundation
import NIOCore
import NIOPosix
@testable import UIPSecKit

/// 「空隧道」：同一份 lwIP 里两个 netif 背靠背——A 发出的 IP 包直接交给 B，反之亦然（不加密）。
/// B 上监听一个端口，每条连进来的 TCP 再接到本机的真实 `127.0.0.1:upstreamPort`（进程内的测试 SSH 服务端）。
/// 用来验证「SSH → socketpair → lwIP TCP → IP 包 → lwIP TCP → 真 socket」这一整条管道，不牵扯 IKE / ESP。
final class NullTunnel: @unchecked Sendable {
    /// 每个空隧道用自己的一对地址（10.9.N.2 → 10.9.N.1）：lwIP 里上一个用例留下的 TIME_WAIT 连接
    /// （服务端那头也在 lwIP 里）四元组不会撞上新连接。真隧道的服务端在远端，没有这个问题。
    nonisolated(unsafe) private static var nextSubnet: UInt8 = 0
    let clientAddress: IPv4Address
    let serverAddress: IPv4Address

    private init() {
        Self.nextSubnet &+= 1
        clientAddress = IPv4Address(10, 9, Self.nextSubnet, 2)
        serverAddress = IPv4Address(10, 9, Self.nextSubnet, 1)
    }

    let stack = LwIPStack.shared
    private(set) var client: LwIPInterface!
    private(set) var server: LwIPInterface!
    private var listener: LwIPTCPListener?
    /// 两个方向各转了多少个 IP 包（测试里用来确认真的走了隧道）。
    private(set) var packets = (clientToServer: 0, serverToClient: 0)
    /// 丢弃 A → B 的包（模拟隧道黑洞）。
    var dropClientToServer = false

    static func make(upstreamPort: Int, listenPort: UInt16 = 22) async throws -> NullTunnel {
        let tunnel = NullTunnel()
        try await tunnel.stack.eventLoop.submit {
            try tunnel.setUp(upstreamPort: upstreamPort, listenPort: listenPort)
        }.get()
        return tunnel
    }

    private func setUp(upstreamPort: Int, listenPort: UInt16) throws {
        let loop = stack.eventLoop
        client = try LwIPInterface(address: clientAddress) { [weak self] packet in
            guard let self else { return }
            guard !dropClientToServer else { return }
            packets.clientToServer += 1
            loop.execute { [self] in server.input(packet) }
        }
        server = try LwIPInterface(address: serverAddress) { [weak self] packet in
            guard let self else { return }
            packets.serverToClient += 1
            loop.execute { [self] in client.input(packet) }
        }
        listener = try LwIPTCPBridge.listen(on: server, port: listenPort) { fd in
            Glue.connect(fd: fd, toLocalPort: upstreamPort, on: loop)
        }
    }

    func dialer() -> LwIPTCPDialer {
        let client = self.client!
        return LwIPTCPDialer(interface: { client })
    }

    func tearDown() async {
        try? await stack.eventLoop.submit { [self] in
            listener?.close()
            listener = nil
            client.remove()
            server.remove()
        }.get()
    }

    /// 当前活着的 TCP 桥（lwIP 连接）数。
    func liveBridges() async throws -> Int {
        try await stack.eventLoop.submit { LwIPTCPBridge.liveCount }.get()
    }
}

/// 把一个已连接的 socket 和一条新开的本机 TCP 连接双向接起来（含半关闭）。
enum Glue {
    static func connect(fd: CInt, toLocalPort port: Int, on loop: any EventLoop) {
        // 两头都接好之前不读，否则先到的字节（SSH 版本行）落到 pipeline 尾部被丢掉。
        let left = ClientBootstrap(group: loop)
            .channelOption(.allowRemoteHalfClosure, value: true)
            .channelOption(.autoRead, value: false)
            .withConnectedSocket(fd)
        left.whenSuccess { leftChannel in
            ClientBootstrap(group: loop)
                .channelOption(.allowRemoteHalfClosure, value: true)
                .connect(host: "127.0.0.1", port: port)
                .whenComplete { outcome in
                    switch outcome {
                    case .failure:
                        leftChannel.close(promise: nil)
                    case .success(let rightChannel):
                        let (a, b) = GlueHandler.pair()
                        try? leftChannel.pipeline.syncOperations.addHandler(a)
                        try? rightChannel.pipeline.syncOperations.addHandler(b)
                        leftChannel.setOption(.autoRead, value: true).whenSuccess { leftChannel.read() }
                    }
                }
        }
    }
}

final class GlueHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer
    private var partner: GlueHandler?
    private var context: ChannelHandlerContext?

    static func pair() -> (GlueHandler, GlueHandler) {
        let a = GlueHandler(), b = GlueHandler()
        a.partner = b
        b.partner = a
        return (a, b)
    }

    func handlerAdded(context: ChannelHandlerContext) { self.context = context }
    func handlerRemoved(context: ChannelHandlerContext) { self.context = nil; partner = nil }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        partner?.context?.write(data, promise: nil)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        partner?.context?.flush()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case ChannelEvent.inputClosed = event { partner?.context?.close(mode: .output, promise: nil) }
    }

    func channelInactive(context: ChannelHandlerContext) {
        partner?.context?.close(promise: nil)
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }
}
