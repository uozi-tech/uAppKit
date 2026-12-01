#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import CLwIP
import NIOCore
import NIOPosix

/// 一条 lwIP TCP 连接与一对 socketpair 的一端接在一起：另一端交出去（给 SSH 当普通 socket 用）。
///
/// 两个方向都有背压：lwIP 的发送缓冲满了就不再从 socket 读；socket 那头还没写完的数据不确认给 lwIP（`tcp_recved`），
/// lwIP 的接收窗口随之收紧。半关闭两头都传：socket 读到 EOF → lwIP `tcp_shutdown`（只关发送）；
/// lwIP 收到 FIN → socket 关写端。全部在 lwIP 线程上跑。
final class LwIPTCPBridge: @unchecked Sendable {
    private let stack: LwIPStack
    private var pcb: UnsafeMutablePointer<tcp_pcb>?
    private var channel: (any Channel)?
    /// socket 读进来、lwIP 还没收下的字节。
    private var pending = ByteBuffer()
    /// socket 这一端还没挂上 NIO 时 lwIP 已经收到的字节（对端连上就先说话，例如 SSH 的版本行），挂上后先写出去。
    private var early = ByteBuffer()
    /// 对端的 FIN 在 socket 挂上之前就到了。
    private var earlyEOF = false
    /// socket 那头读到了 EOF（等 `pending` 发完再关 lwIP 的发送方向）。
    private var socketInputClosed = false
    private var lwipInputClosed = false
    private var finished = false
    /// 连接（主动连）的结果。
    private var connectPromise: EventLoopPromise<Void>?
    /// 主动连时所在的接口（记连接数，隧道据此判断还有没有人在用）。
    private var interface: LwIPInterface?
    /// 自己持有自己，直到两头都收尾（lwIP 回调里只拿到一个裸指针）。
    private var retainSelf: LwIPTCPBridge? {
        didSet {
            if oldValue == nil, retainSelf != nil { Self.liveCount += 1 }
            if oldValue != nil, retainSelf == nil { Self.liveCount -= 1 }
        }
    }
    /// 还活着的桥（只在 lwIP 线程上读写；测试用来确认连接都收尾了）。
    nonisolated(unsafe) static var liveCount = 0

    private init(stack: LwIPStack) {
        self.stack = stack
    }

    // MARK: - 主动连

    /// 经 `interface` 连到 `address:port`，连上后返回 socketpair 交出去的那一端。
    static func connect(via interface: LwIPInterface, to address: IPv4Address, port: UInt16,
                        timeout: Duration) async throws -> CInt {
        let stack = interface.stack
        let promise = stack.eventLoop.makePromise(of: CInt.self)
        stack.eventLoop.execute {
            let bridge = LwIPTCPBridge(stack: stack)
            bridge.startConnect(via: interface, to: address, port: port, timeout: timeout, result: promise)
        }
        return try await promise.futureResult.get()
    }

    private func startConnect(via interface: LwIPInterface, to address: IPv4Address, port: UInt16,
                              timeout: Duration, result: EventLoopPromise<CInt>) {
        guard !interface.isRemoved, let pcb = tcp_new_ip_type(UInt8(IPADDR_TYPE_V4.rawValue)) else {
            result.fail(LwIPError(err_t(ERR_MEM.rawValue), "tcp_new"))
            return
        }
        retainSelf = self
        self.pcb = pcb
        self.interface = interface
        interface.connectionCount += 1
        install(on: pcb)
        tcp_bind_netif(pcb, interface.netif)
        clwip_tcp_nagle_disable(pcb)
        let connected = stack.eventLoop.makePromise(of: Void.self)
        connectPromise = connected
        var remote = clwip_ip_addr(address.value)
        let status = tcp_connect(pcb, &remote, port) { arg, _, err in
            guard let arg else { return err_t(ERR_ARG.rawValue) }
            let bridge = Unmanaged<LwIPTCPBridge>.fromOpaque(arg).takeUnretainedValue()
            bridge.connectPromise?.succeed()
            bridge.connectPromise = nil
            return .ok
        }
        guard status == .ok else {
            connectPromise = nil
            abortPCB()
            finish()
            result.fail(LwIPError(status, "tcp_connect"))
            return
        }
        let timer = stack.eventLoop.scheduleTask(in: TimeAmount(timeout)) { [weak self] in
            guard let self, let promise = connectPromise else { return }
            connectPromise = nil
            abortPCB()
            finish()
            promise.fail(LwIPTCPTimeout())
        }
        connected.futureResult.whenComplete { [self] outcome in
            timer.cancel()
            switch outcome {
            case .failure(let error):
                result.fail(error)
            case .success:
                do {
                    result.succeed(try attachSocketPair())
                } catch {
                    abortPCB()
                    finish()
                    result.fail(error)
                }
            }
        }
    }

    // MARK: - 被动连（lwIP 里的监听，测试与隧道内服务用）

    /// 在 `interface` 上监听 `port`，每来一条连接回调一次 socketpair 交出去的那一端。返回的对象 `close()` 停止监听。
    static func listen(on interface: LwIPInterface, port: UInt16,
                       accept: @escaping @Sendable (CInt) -> Void) throws -> LwIPTCPListener {
        interface.stack.eventLoop.preconditionInEventLoop()
        return try LwIPTCPListener(interface: interface, port: port, accept: accept)
    }

    static func adopt(_ pcb: UnsafeMutablePointer<tcp_pcb>, stack: LwIPStack) throws -> CInt {
        let bridge = LwIPTCPBridge(stack: stack)
        bridge.retainSelf = bridge
        bridge.pcb = pcb
        bridge.install(on: pcb)
        clwip_tcp_nagle_disable(pcb)
        do {
            return try bridge.attachSocketPair()
        } catch {
            bridge.abortPCB()
            bridge.finish()
            throw error
        }
    }

    // MARK: - lwIP 回调

    private func install(on pcb: UnsafeMutablePointer<tcp_pcb>) {
        tcp_arg(pcb, Unmanaged.passUnretained(self).toOpaque())
        tcp_recv(pcb) { arg, _, packet, err in
            guard let arg else { return err_t(ERR_ARG.rawValue) }
            return Unmanaged<LwIPTCPBridge>.fromOpaque(arg).takeUnretainedValue().received(packet)
        }
        tcp_sent(pcb) { arg, _, _ in
            guard let arg else { return .ok }
            Unmanaged<LwIPTCPBridge>.fromOpaque(arg).takeUnretainedValue().flushPending()
            return .ok
        }
        tcp_err(pcb) { arg, err in
            // pcb 已经被 lwIP 释放了。
            guard let arg else { return }
            let bridge = Unmanaged<LwIPTCPBridge>.fromOpaque(arg).takeUnretainedValue()
            bridge.pcb = nil
            if let promise = bridge.connectPromise {
                bridge.connectPromise = nil
                promise.fail(LwIPError(err, "tcp_connect"))
            }
            bridge.finish()
        }
    }

    /// lwIP 收到数据（`packet == nil` 是对端 FIN）。
    private func received(_ packet: UnsafeMutablePointer<pbuf>?) -> err_t {
        guard let packet else {
            lwipInputClosed = true
            if let channel {
                channel.close(mode: .output, promise: nil)
            } else {
                earlyEOF = true
            }
            closeIfDone()
            return .ok
        }
        guard !finished else {
            pbuf_free(packet)
            return .ok
        }
        let length = Int(packet.pointee.tot_len)
        var buffer = ByteBufferAllocator().buffer(capacity: length)
        buffer.writeWithUnsafeMutableBytes(minimumWritableBytes: length) { raw in
            Int(pbuf_copy_partial(packet, raw.baseAddress, UInt16(length), 0))
        }
        pbuf_free(packet)
        guard channel != nil else {
            early.writeBuffer(&buffer)
            return .ok
        }
        deliver(buffer)
        return .ok
    }

    /// 写进 socket 之后再告诉 lwIP 收下了，lwIP 的接收窗口就跟着 socket 那头的消费速度走。
    private func deliver(_ buffer: ByteBuffer) {
        guard let channel else { return }
        let length = buffer.readableBytes
        channel.writeAndFlush(buffer).whenSuccess { [self] in
            guard let pcb else { return }
            var left = length
            while left > 0 {
                let chunk = min(left, Int(UInt16.max))
                tcp_recved(pcb, UInt16(chunk))
                left -= chunk
            }
        }
    }

    // MARK: - socket 一端

    private func attachSocketPair() throws -> CInt {
        var fds: [CInt] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            throw LwIPError(err_t(ERR_MEM.rawValue), "socketpair errno \(errno)")
        }
        var one: CInt = 1
        for fd in fds {
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<CInt>.size))
        }
        let ours = fds[1]
        let handler = SocketSide(bridge: self)
        // withConnectedSocket 在 lwIP 线程上同步完成（同一个 EventLoop），返回前通道已经挂好。
        let future = ClientBootstrap(group: stack.eventLoop)
            .channelOption(.autoRead, value: false)
            .channelOption(.allowRemoteHalfClosure, value: true)
            .channelInitializer { $0.pipeline.addHandler(handler) }
            .withConnectedSocket(ours)
        future.whenComplete { [self] outcome in
            switch outcome {
            case .success(let channel):
                guard !finished else {
                    channel.close(promise: nil)
                    return
                }
                self.channel = channel
                if early.readableBytes > 0 {
                    let buffered = early
                    early = ByteBuffer()
                    deliver(buffered)
                }
                if earlyEOF { channel.close(mode: .output, promise: nil) }
                channel.read()
            case .failure:
                close(ours)
                abortPCB()
                finish()
            }
        }
        return fds[0]
    }

    /// socket 读到一段数据。
    fileprivate func socketRead(_ data: ByteBuffer) {
        var data = data
        pending.writeBuffer(&data)
        flushPending()
    }

    fileprivate func socketInputEnded() {
        socketInputClosed = true
        flushPending()
    }

    fileprivate func socketClosed() {
        channel = nil
        if pcb != nil, !finished {
            // socket 整个没了（SSH 那头关了连接）：把还没发的发完再关 lwIP 连接。
            socketInputClosed = true
            flushPending()
        }
        closeIfDone()
    }

    /// 把 `pending` 尽量塞进 lwIP，塞完了才从 socket 接着读。
    private func flushPending() {
        guard let pcb, !finished else { return }
        var wrote = false
        while pending.readableBytes > 0 {
            let room = Int(clwip_tcp_sndbuf(pcb))
            guard room > 0 else { break }
            let chunk = min(pending.readableBytes, room, Int(UInt16.max))
            let status = pending.withUnsafeReadableBytes { raw in
                tcp_write(pcb, raw.baseAddress, UInt16(chunk), UInt8(TCP_WRITE_FLAG_COPY))
            }
            if status == err_t(ERR_MEM.rawValue) { break }
            guard status == .ok else {
                abortPCB()
                finish()
                return
            }
            pending.moveReaderIndex(forwardBy: chunk)
            wrote = true
        }
        if wrote { tcp_output(pcb) }
        if pending.readableBytes == 0 {
            pending.discardReadBytes()
            if socketInputClosed {
                tcp_shutdown(pcb, 0, 1)
                closeIfDone()
            } else {
                channel?.read()
            }
        }
    }

    /// 两个方向都结束了：正常关闭 lwIP 连接、放开自己。
    private func closeIfDone() {
        guard !finished, socketInputClosed, lwipInputClosed || channel == nil, pending.readableBytes == 0 else { return }
        if let pcb {
            tcp_arg(pcb, nil)
            if tcp_close(pcb) != .ok { tcp_abort(pcb) }
            self.pcb = nil
        }
        finish()
    }

    private func abortPCB() {
        guard let pcb else { return }
        tcp_arg(pcb, nil)
        tcp_abort(pcb)
        self.pcb = nil
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        if let pcb {
            tcp_arg(pcb, nil)
            tcp_abort(pcb)
            self.pcb = nil
        }
        channel?.close(promise: nil)
        channel = nil
        interface?.connectionCount -= 1
        interface = nil
        // 放开自持有放到下一轮：现在可能还在 lwIP 的回调里。
        stack.eventLoop.execute { [self] in retainSelf = nil }
    }
}

/// socketpair 留在我们这边那一端的 handler。
private final class SocketSide: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    let bridge: LwIPTCPBridge

    init(bridge: LwIPTCPBridge) { self.bridge = bridge }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        bridge.socketRead(unwrapInboundIn(data))
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case ChannelEvent.inputClosed = event { bridge.socketInputEnded() }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        bridge.socketClosed()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }
}

/// lwIP 里的 TCP 监听。
public final class LwIPTCPListener: @unchecked Sendable {
    private var pcb: UnsafeMutablePointer<tcp_pcb>?
    private let stack: LwIPStack
    private let accept: @Sendable (CInt) -> Void

    fileprivate init(interface: LwIPInterface, port: UInt16, accept: @escaping @Sendable (CInt) -> Void) throws {
        stack = interface.stack
        self.accept = accept
        guard let fresh = tcp_new_ip_type(UInt8(IPADDR_TYPE_V4.rawValue)) else {
            throw LwIPError(err_t(ERR_MEM.rawValue), "tcp_new")
        }
        tcp_bind_netif(fresh, interface.netif)
        var any = clwip_ip_addr(interface.address.value)
        let bound = tcp_bind(fresh, &any, port)
        guard bound == .ok else {
            tcp_abort(fresh)
            throw LwIPError(bound, "tcp_bind")
        }
        // 握手还没完成的连接最多排 32 条（排满了 lwIP 直接丢 SYN，对端要等 3 秒重传）。
        guard let listening = tcp_listen_with_backlog(fresh, 32) else {
            throw LwIPError(err_t(ERR_MEM.rawValue), "tcp_listen")
        }
        pcb = listening
        tcp_arg(listening, Unmanaged.passUnretained(self).toOpaque())
        tcp_accept(listening) { arg, newPCB, err in
            guard let arg, let newPCB, err == .ok else { return err_t(ERR_VAL.rawValue) }
            let listener = Unmanaged<LwIPTCPListener>.fromOpaque(arg).takeUnretainedValue()
            do {
                let fd = try LwIPTCPBridge.adopt(newPCB, stack: listener.stack)
                listener.accept(fd)
                return .ok
            } catch {
                return err_t(ERR_ABRT.rawValue)
            }
        }
    }

    /// 停止监听（已经接受的连接不受影响）。在 lwIP 线程上调。
    public func close() {
        stack.eventLoop.preconditionInEventLoop()
        guard let pcb else { return }
        tcp_arg(pcb, nil)
        tcp_close(pcb)
        self.pcb = nil
    }
}

/// lwIP 里的 TCP 连接没在时限内连上。
public struct LwIPTCPTimeout: Error, Sendable {}

extension TimeAmount {
    init(_ duration: Duration) {
        let (seconds, attoseconds) = duration.components
        self = .nanoseconds(seconds * 1_000_000_000 + attoseconds / 1_000_000_000)
    }
}
