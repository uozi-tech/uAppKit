import CLwIP
import NIOCore

/// 经隧道问 DNS（A 记录，UDP 53）：查询从 `interface` 发出，所以问的是 VPN 推下来的、只在内网可达的 DNS。
///
/// 只做隧道要的最少一件事：一个名字换一个 IPv4 地址。不缓存（SSH 建连本来就不频繁）。
enum LwIPDNSResolver {
    struct Failure: Error, Equatable {
        enum Reason: Equatable { case timeout, nameError, noAddress, malformed }
        let reason: Reason
    }

    /// 按顺序问 `servers`，每台最多问 `attempts` 次、每次等 `timeout`；第一个有地址的回答为准。
    static func resolve(_ name: String, servers: [IPv4Address], via interface: LwIPInterface,
                        attempts: Int = 2, timeout: TimeAmount = .seconds(2)) async throws -> IPv4Address {
        var last = Failure(reason: .noAddress)
        for server in servers {
            for _ in 0..<attempts {
                let promise = interface.stack.eventLoop.makePromise(of: IPv4Address.self)
                interface.stack.eventLoop.execute {
                    LwIPDNSQuery(name: name, server: server, interface: interface, timeout: timeout, result: promise).start()
                }
                do {
                    return try await promise.futureResult.get()
                } catch let failure as Failure {
                    last = failure
                    // 服务器明确说没这个名字：换服务器也不会有，直接报。
                    if failure.reason == .nameError { throw failure }
                    if failure.reason != .timeout { break }
                }
            }
        }
        throw last
    }

    static func query(name: String, id: UInt16) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.appendU16(id)
        bytes.appendU16(0x0100) // 标准查询、要求递归
        bytes.appendU16(1)
        bytes.appendU16(0)
        bytes.appendU16(0)
        bytes.appendU16(0)
        for label in name.split(separator: ".") {
            let utf8 = Array(label.utf8.prefix(63))
            bytes.append(UInt8(utf8.count))
            bytes += utf8
        }
        bytes.append(0)
        bytes.appendU16(1) // A
        bytes.appendU16(1) // IN
        return bytes
    }

    /// 解析回答，取第一条 A 记录。
    static func parse(_ bytes: [UInt8], id: UInt16) throws -> IPv4Address? {
        var r = ByteReader(bytes)
        guard try r.u16() == id else { return nil } // 不是这次的回答，忽略
        let flags = try r.u16()
        guard flags & 0x8000 != 0 else { return nil }
        switch flags & 0x000F {
        case 0: break
        case 3: throw Failure(reason: .nameError)
        default: throw Failure(reason: .noAddress)
        }
        let questions = Int(try r.u16())
        let answers = Int(try r.u16())
        _ = try r.u16()
        _ = try r.u16()
        for _ in 0..<questions {
            try skipName(&r)
            _ = try r.take(4)
        }
        for _ in 0..<answers {
            try skipName(&r)
            let type = try r.u16()
            let klass = try r.u16()
            _ = try r.u32()
            let length = Int(try r.u16())
            let data = try r.take(length)
            if type == 1, klass == 1, length == 4 { return IPv4Address(bytes: data) }
        }
        throw Failure(reason: .noAddress)
    }

    private static func skipName(_ r: inout ByteReader) throws {
        for _ in 0..<128 {
            let length = try r.u8()
            if length == 0 { return }
            if length & 0xC0 == 0xC0 {
                _ = try r.u8()
                return
            }
            _ = try r.take(Int(length))
        }
        throw Failure(reason: .malformed)
    }
}

/// 一次 DNS 查询（一个 lwIP UDP pcb），只在 lwIP 线程上用。
private final class LwIPDNSQuery: @unchecked Sendable {  // 只在 lwIP 线程上用
    private let name: String
    private let server: IPv4Address
    private let interface: LwIPInterface
    private let timeout: TimeAmount
    private let result: EventLoopPromise<IPv4Address>
    private let id = UInt16.random(in: .min ... .max)
    private var pcb: UnsafeMutablePointer<udp_pcb>?
    private var timer: Scheduled<Void>?
    private var retainSelf: LwIPDNSQuery?

    init(name: String, server: IPv4Address, interface: LwIPInterface, timeout: TimeAmount,
         result: EventLoopPromise<IPv4Address>) {
        self.name = name
        self.server = server
        self.interface = interface
        self.timeout = timeout
        self.result = result
    }

    func start() {
        guard !interface.isRemoved, let pcb = udp_new_ip_type(UInt8(IPADDR_TYPE_V4.rawValue)) else {
            result.fail(LwIPDNSResolver.Failure(reason: .timeout))
            return
        }
        self.pcb = pcb
        retainSelf = self
        udp_bind_netif(pcb, interface.netif)
        udp_recv(pcb, { arg, _, packet, _, _ in
            guard let packet else { return }
            defer { pbuf_free(packet) }
            guard let arg else { return }
            let query = Unmanaged<LwIPDNSQuery>.fromOpaque(arg).takeUnretainedValue()
            var bytes = [UInt8](repeating: 0, count: Int(packet.pointee.tot_len))
            bytes.withUnsafeMutableBytes { raw in
                _ = pbuf_copy_partial(packet, raw.baseAddress, UInt16(raw.count), 0)
            }
            query.received(bytes)
        }, Unmanaged.passUnretained(self).toOpaque())
        let message = LwIPDNSResolver.query(name: name, id: id)
        guard let packet = pbuf_alloc(PBUF_TRANSPORT, UInt16(message.count), PBUF_RAM) else {
            finish(.failure(LwIPDNSResolver.Failure(reason: .timeout)))
            return
        }
        message.withUnsafeBytes { _ = pbuf_take(packet, $0.baseAddress, UInt16($0.count)) }
        var destination = clwip_ip_addr(server.value)
        _ = udp_sendto(pcb, packet, &destination, 53)
        pbuf_free(packet)
        timer = interface.stack.eventLoop.scheduleTask(in: timeout) { [weak self] in
            self?.finish(.failure(LwIPDNSResolver.Failure(reason: .timeout)))
        }
    }

    private func received(_ bytes: [UInt8]) {
        do {
            guard let address = try LwIPDNSResolver.parse(bytes, id: id) else { return }
            finish(.success(address))
        } catch {
            finish(.failure(error))
        }
    }

    private func finish(_ outcome: Result<IPv4Address, any Error>) {
        guard let pcb else { return }
        timer?.cancel()
        udp_recv(pcb, nil, nil)
        udp_remove(pcb)
        self.pcb = nil
        result.completeWith(outcome)
        // 现在可能还在 lwIP 的回调里，下一轮再放开自己。
        interface.stack.eventLoop.execute { [self] in retainSelf = nil }
    }
}
