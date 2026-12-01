import CLwIP
import NIOCore

/// lwIP 里的一个网络接口（netif）：一条隧道的内层。
///
/// lwIP 要发出去的 IP 包交给 `output`（隧道把它加密成 ESP 发走）；隧道解出来的 IP 包用 `input(_:)` 交回 lwIP。
/// 只能在 `LwIPStack.shared.eventLoop` 上创建、使用、`remove()`。
public final class LwIPInterface: @unchecked Sendable {
    public typealias Output = (ByteBuffer) -> Void

    public let address: IPv4Address
    public let netmask: IPv4Address
    public let mtu: Int
    let stack: LwIPStack
    let netif: UnsafeMutablePointer<netif>
    private let output: Output
    private(set) var isRemoved = false
    /// 经这个接口主动连出去、还没收尾的 TCP 连接数（只在 lwIP 线程上读写）。
    public internal(set) var connectionCount = 0 {
        didSet { if connectionCount != oldValue { connectionsChanged?(connectionCount) } }
    }
    /// 连接数变了（lwIP 线程上调）。隧道用它在最后一条连接收尾后开始计时、到点断开。
    public var connectionsChanged: ((Int) -> Void)?

    /// 加一个 netif 并立即启用。`output` 在 lwIP 线程上同步调用，里面不能再调 lwIP（要调就 `execute` 排到之后）。
    public init(address: IPv4Address, netmask: IPv4Address = IPv4Address(255, 255, 255, 255), mtu: Int = 1400,
                stack: LwIPStack = .shared, output: @escaping Output) throws {
        stack.eventLoop.preconditionInEventLoop()
        self.address = address
        self.netmask = netmask
        self.mtu = mtu
        self.stack = stack
        self.output = output
        netif = .allocate(capacity: 1)
        netif.initialize(to: CLwIP.netif())
        var ip = clwip_ip4(address.value)
        var mask = clwip_ip4(netmask.value)
        var gateway = clwip_ip4(0)
        let state = Unmanaged.passUnretained(self).toOpaque()
        let added = netif_add(netif, &ip, &mask, &gateway, state, { netif in
            guard let netif else { return err_t(ERR_ARG.rawValue) }
            netif.pointee.output = { netif, packet, _ in
                guard let netif, let packet, let state = netif.pointee.state else { return err_t(ERR_ARG.rawValue) }
                Unmanaged<LwIPInterface>.fromOpaque(state).takeUnretainedValue().emit(packet)
                return .ok
            }
            netif.pointee.name = (0x75, 0x74) // "ut"
            return .ok
        }, { packet, netif in
            ip4_input(packet, netif)
        })
        guard added != nil else {
            netif.deinitialize(count: 1)
            netif.deallocate()
            throw LwIPError(err_t(ERR_IF.rawValue), "netif_add")
        }
        netif.pointee.mtu = UInt16(mtu)
        netif_set_link_up(netif)
        netif_set_up(netif)
    }

    deinit {
        precondition(isRemoved, "LwIPInterface 释放前要先 remove()")
    }

    /// lwIP 要发出的一个 IP 包。
    private func emit(_ packet: UnsafeMutablePointer<pbuf>) {
        let length = Int(packet.pointee.tot_len)
        var buffer = ByteBufferAllocator().buffer(capacity: length)
        buffer.writeWithUnsafeMutableBytes(minimumWritableBytes: length) { raw in
            Int(pbuf_copy_partial(packet, raw.baseAddress, UInt16(length), 0))
        }
        output(buffer)
    }

    /// 交给 lwIP 一个收到的（已解密的）IP 包。
    public func input(_ packet: ByteBuffer) {
        stack.eventLoop.preconditionInEventLoop()
        guard !isRemoved, packet.readableBytes > 0, packet.readableBytes <= Int(UInt16.max) else { return }
        guard let pbuf = pbuf_alloc(PBUF_RAW, UInt16(packet.readableBytes), PBUF_POOL) else { return }
        packet.withUnsafeReadableBytes { raw in
            _ = pbuf_take(pbuf, raw.baseAddress, UInt16(raw.count))
        }
        if netif.pointee.input(pbuf, netif) != .ok {
            pbuf_free(pbuf)
        }
    }

    /// 拆掉 netif。绑在它上面的 TCP 连接要先关掉（`LwIPTCPBridge` 会在 netif 没了时自己收尾）。
    public func remove() {
        stack.eventLoop.preconditionInEventLoop()
        guard !isRemoved else { return }
        // 先拆 netif 再记「已拆」：netif_remove 会中止绑在这个地址上的 TCP 连接，RST 还要从这里发出去。
        netif_set_down(netif)
        netif_remove(netif)
        isRemoved = true
        netif.deinitialize(count: 1)
        netif.deallocate()
    }
}
