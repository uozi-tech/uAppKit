import Foundation
import Logging
import NIOCore
import NIOPosix

/// 一条用户态 IPsec 隧道：IKEv2 协商、ESP（UDP 4500）收发、lwIP 里的一个 netif。
///
/// 只承载 uTerm 自己经 `dialer` 建的 TCP 连接，不碰系统路由。所有状态都在 `LwIPStack.shared.eventLoop` 上。
public final class IPSecTunnel: @unchecked Sendable {
    public enum State: Sendable, Equatable {
        case connecting
        case established(IPSecTunnelParameters)
        case closed(IPSecError?)
    }

    private let stack: LwIPStack
    private let logger: Logger
    private let server: SocketAddress
    private let ikePort: Int
    private let nattPort: Int
    private var channel: (any Channel)?
    private var session: (any IPSecKeyExchange)?
    private var interface: LwIPInterface?
    /// 入方向 SPI → SA；出方向用最新装上的那个。
    private var inboundSAs: [UInt32: ESPSecurityAssociation] = [:]
    private var outboundSA: ESPSecurityAssociation?
    private var keepalive: RepeatedTask?
    private var establishPromise: EventLoopPromise<IPSecTunnelParameters>?
    private var closedPromise: EventLoopPromise<IPSecError?>
    private(set) var state: State = .connecting
    /// 最后一条连接收尾后这么久没有新连接就断开（`nil` 不自动断）。
    private let idleTimeout: Duration?
    private var idleTimer: Scheduled<Void>?
    /// 隧道没结束前自己持有自己（像一条连接：没人引用也照常运行，直到关闭、空闲断开或被对端删除）。
    private var retainSelf: IPSecTunnel?

    private init(stack: LwIPStack, configuration: IPSecConfiguration, idleTimeout: Duration?, logger: Logger) {
        self.stack = stack
        server = configuration.server
        ikePort = configuration.server.port ?? 500
        nattPort = configuration.natTraversalPort
        self.idleTimeout = idleTimeout
        self.logger = logger
        closedPromise = stack.eventLoop.makePromise()
    }

    /// 建隧道：开 UDP、协商，到拿到虚拟地址、装上第一个 CHILD SA 为止。
    ///
    /// `idleTimeout`：经隧道的 TCP 连接全部收尾（或建好后一直没人连）这么久后自动断开。
    public static func establish(_ configuration: IKEv2SessionConfiguration, timeout: Duration = .seconds(30),
                                 idleTimeout: Duration? = nil,
                                 logger: Logger = Logger(label: "UIPSecKit.tunnel"),
                                 stack: LwIPStack = .shared) async throws -> IPSecTunnel {
        try await establish(.ikev2(configuration), timeout: timeout, idleTimeout: idleTimeout, logger: logger, stack: stack)
    }

    public static func establish(_ configuration: IPSecConfiguration, timeout: Duration = .seconds(30),
                                 idleTimeout: Duration? = nil,
                                 logger: Logger = Logger(label: "UIPSecKit.tunnel"),
                                 stack: LwIPStack = .shared) async throws -> IPSecTunnel {
        let tunnel = IPSecTunnel(stack: stack, configuration: configuration, idleTimeout: idleTimeout, logger: logger)
        let loop = stack.eventLoop
        let bindHost = configuration.server.protocol == .inet6 ? "::" : "0.0.0.0"
        let channel = try await DatagramBootstrap(group: loop)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(DatagramHandler(tunnel: tunnel))
                }
            }
            .bind(host: bindHost, port: 0).get()
        let established = try await loop.submit { [tunnel] () -> EventLoopFuture<IPSecTunnelParameters> in
            tunnel.channel = channel
            tunnel.retainSelf = tunnel
            let promise = loop.makePromise(of: IPSecTunnelParameters.self)
            tunnel.establishPromise = promise
            let send: ([UInt8], Bool) -> Void = { [weak tunnel] bytes, natt in tunnel?.sendIKE(bytes, natt: natt) }
            let events: (IPSecKeyExchangeEvent) -> Void = { [weak tunnel] event in tunnel?.handle(event) }
            let session: any IPSecKeyExchange = switch configuration {
            case .ikev2(let ikev2):
                IKEv2Session(configuration: ikev2, eventLoop: loop, logger: logger, send: send, events: events)
            case .ikev1(let ikev1):
                IKEv1Session(configuration: ikev1, eventLoop: loop, logger: logger, send: send, events: events)
            }
            tunnel.session = session
            // UDP socket 可能自己没了：iOS 挂起 App 时系统会收走它；网络切换时发送出错（ENETUNREACH 之类），
            // NIO 也会关掉通道。之后发什么都静默丢掉，隧道必须跟着结束，否则隧道表会一直把它当可用的交出去。
            channel.closeFuture.whenComplete { [weak tunnel] _ in tunnel?.socketClosed() }
            session.start()
            let deadline = loop.scheduleTask(in: TimeAmount(timeout)) { [weak tunnel] in
                tunnel?.shutdown(.noResponse)
            }
            promise.futureResult.whenComplete { _ in deadline.cancel() }
            return promise.futureResult
        }.get()
        do {
            _ = try await established.get()
        } catch {
            await tunnel.close()
            throw error
        }
        return tunnel
    }

    /// 隧道里的网络接口；隧道断了抛 `IPSecError`。
    public func currentInterface() async throws -> LwIPInterface {
        try await stack.eventLoop.submit { [self] in
            guard case .established = state, let interface else { throw closedError }
            return interface
        }.get()
    }

    /// 协商好的参数（虚拟地址、DNS）。
    public var parameters: IPSecTunnelParameters? {
        get async {
            try? await stack.eventLoop.submit { [self] in
                if case .established(let parameters) = state { return parameters }
                return nil
            }.get()
        }
    }

    private let closedLock = NSLock()
    private var closedFlag = false
    private var installedCount = 0
    /// 一共装过几个 ESP SA（第一个加上每次重协商；测试用来确认重协商真的发生了）。
    var installedChildSACount: Int { closedLock.withLock { installedCount } }
    /// 隧道已经结束（任意线程可读）。
    public var isClosed: Bool { closedLock.withLock { closedFlag } }

    /// 隧道结束时完成（`nil` 是本端主动关的）。
    public var closed: EventLoopFuture<IPSecError?> { closedPromise.futureResult }

    /// 经 VPN 推下来的 DNS 解析主机名。没有推 DNS 时抛 `LwIPDialError.unresolvedHost`。
    public func resolve(_ host: String) async throws -> IPv4Address {
        let (interface, servers) = try await stack.eventLoop.submit { [self] in
            guard case .established(let parameters) = state, let interface else { throw closedError }
            return (interface, parameters.dnsServers)
        }.get()
        guard !servers.isEmpty else { throw LwIPDialError.unresolvedHost(host) }
        return try await LwIPDNSResolver.resolve(host, servers: servers, via: interface)
    }

    /// 本端关闭：发 DELETE，拆 netif（上面的 TCP 连接一并中止）。
    public func close() async {
        try? await stack.eventLoop.submit { [self] in
            session?.close()
            shutdown(nil)
        }.get()
    }

    /// 没有连接在用就关掉，返回隧道是否已经结束。App 从挂起 / 睡眠回来时用：那之前的隧道多半已经死了，
    /// 而存活检测要一分多钟才发现。
    func closeIfIdle() async -> Bool {
        (try? await stack.eventLoop.submit { [self] in
            if case .closed = state { return true }
            guard case .established = state, interface?.connectionCount == 0 else { return false }
            session?.close()
            shutdown(nil)
            return true
        }.get()) ?? false
    }

    /// 测试用：像系统收走 socket 那样关掉 UDP 通道（不经 `close()`）。
    func dropSocketForTesting() async {
        try? await stack.eventLoop.submit { [self] in channel?.close(promise: nil) }.get()
    }

    private var closedError: IPSecError {
        if case .closed(let error?) = state { return error }
        return .deletedByPeer
    }

    // MARK: - lwIP 线程上

    private func handle(_ event: IPSecKeyExchangeEvent) {
        switch event {
        case .established(let parameters):
            do {
                let interface = try LwIPInterface(address: parameters.virtualAddress, stack: stack) { [weak self] packet in
                    self?.sendESP(packet)
                }
                interface.connectionsChanged = { [weak self] count in self?.connectionsChanged(count) }
                self.interface = interface
            } catch {
                shutdown(.malformed("建不了隧道接口：\(error)"))
                return
            }
            state = .established(parameters)
            startKeepalive()
            connectionsChanged(0)
            logger.info("IPsec 隧道已建立，虚拟地址 \(parameters.virtualAddress)")
            establishPromise?.succeed(parameters)
            establishPromise = nil
        case .childSAInstalled(let sa):
            inboundSAs[sa.inbound.spi] = sa
            outboundSA = sa
            closedLock.withLock { installedCount += 1 }
        case .childSARemoved(let inboundSPI):
            let removed = inboundSAs.removeValue(forKey: inboundSPI)
            if let removed, removed === outboundSA {
                outboundSA = inboundSAs.values.first
            }
        case .terminated(let error):
            shutdown(error)
        }
    }

    private func connectionsChanged(_ count: Int) {
        idleTimer?.cancel()
        idleTimer = nil
        guard count == 0, let idleTimeout, case .established = state else { return }
        idleTimer = stack.eventLoop.scheduleTask(in: TimeAmount(idleTimeout)) { [weak self] in
            guard let self, interface?.connectionCount == 0 else { return }
            logger.info("IPsec 隧道空闲，断开")
            session?.close()
            shutdown(nil)
        }
    }

    /// UDP 通道关了而隧道还没结束（自己关的那次 `state` 已经是 closed，`shutdown` 直接返回）。
    private func socketClosed() {
        if case .connecting = state { shutdown(.noResponse) } else { shutdown(.deadPeer) }
    }

    private func shutdown(_ error: IPSecError?) {
        if case .closed = state { return }
        state = .closed(error)
        closedLock.withLock { closedFlag = true }
        idleTimer?.cancel()
        idleTimer = nil
        keepalive?.cancel()
        keepalive = nil
        if let session {
            self.session = nil
            session.close()
        }
        interface?.remove()
        interface = nil
        inboundSAs = [:]
        outboundSA = nil
        channel?.close(promise: nil)
        channel = nil
        establishPromise?.fail(error ?? .deletedByPeer)
        establishPromise = nil
        closedPromise.succeed(error)
        stack.eventLoop.execute { [self] in retainSelf = nil }
    }

    /// 发 IKE：协商初期到 500，切到 NAT-T 后到 4500 并加 4 字节 non-ESP marker。
    private func sendIKE(_ bytes: [UInt8], natt: Bool) {
        guard let channel else { return }
        var buffer = channel.allocator.buffer(capacity: bytes.count + 4)
        if natt { buffer.writeInteger(UInt32(0)) }
        buffer.writeBytes(bytes)
        write(buffer, port: natt ? nattPort : ikePort)
    }

    /// lwIP 要发的内层 IP 包：用当前出方向 SA 加密，发到 4500。
    private func sendESP(_ packet: ByteBuffer) {
        guard let outboundSA, let channel else { return }
        do {
            let encrypted = try outboundSA.encapsulate(Array(packet.readableBytesView))
            write(channel.allocator.buffer(bytes: encrypted), port: nattPort)
        } catch {
            logger.debug("ESP 封装失败，丢包：\(error)")
        }
    }

    private func write(_ buffer: ByteBuffer, port: Int) {
        guard let channel, let ip = server.ipAddress, let remote = try? SocketAddress(ipAddress: ip, port: port) else { return }
        channel.writeAndFlush(AddressedEnvelope(remoteAddress: remote, data: buffer), promise: nil)
    }

    private func startKeepalive() {
        // NAT 映射常见 30 秒左右过期；20 秒发一个 0xFF 保住（RFC 3948 §2.3）。
        keepalive = stack.eventLoop.scheduleRepeatedTask(initialDelay: .seconds(20), delay: .seconds(20)) { [weak self] _ in
            guard let self, let channel else { return }
            write(channel.allocator.buffer(bytes: [0xFF]), port: nattPort)
        }
    }

    fileprivate func receive(_ envelope: AddressedEnvelope<ByteBuffer>) {
        guard envelope.remoteAddress.ipAddress == server.ipAddress else { return }
        let bytes = Array(envelope.data.readableBytesView)
        switch envelope.remoteAddress.port {
        case ikePort where ikePort != nattPort:
            session?.receive(bytes)
        case nattPort:
            if bytes.count == 1, bytes[0] == 0xFF { return }
            guard bytes.count >= 8 else { return }
            if bytes[0] == 0, bytes[1] == 0, bytes[2] == 0, bytes[3] == 0 {
                session?.receive(Array(bytes[4...]))
                return
            }
            let spi = bytes.u32(at: 0)
            guard let sa = inboundSAs[spi], let interface else { return }
            do {
                let inner = try sa.decapsulate(bytes)
                session?.noteInboundTraffic()
                guard !inner.isEmpty else { return }
                interface.input(ByteBuffer(bytes: inner))
            } catch {
                logger.trace("丢弃 ESP 包：\(error)")
            }
        default:
            return
        }
    }

    private final class DatagramHandler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = AddressedEnvelope<ByteBuffer>
        weak var tunnel: IPSecTunnel?

        init(tunnel: IPSecTunnel) { self.tunnel = tunnel }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            tunnel?.receive(unwrapInboundIn(data))
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) {
            // ICMP 端口不可达之类的读错误不影响隧道，重传会兜住。
        }
    }
}
