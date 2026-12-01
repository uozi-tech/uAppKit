import USSHCore

/// 经一个 lwIP 接口建 TCP 的拨号器（`SSHDialer`）：SSH 拿到的是一条普通 socket，另一头接在 lwIP 的 TCP 连接上。
///
/// 主机名交给 `resolve` 换成隧道里的 IPv4 地址（隧道用 VPN 推下来的 DNS 解析）；不给 `resolve` 时只认 IP 字面量。
public struct LwIPTCPDialer: SSHDialer {
    public typealias Resolver = @Sendable (String) async throws -> IPv4Address

    let interface: @Sendable () async throws -> LwIPInterface
    let resolve: Resolver?

    /// `interface` 每次拨号时取：隧道可能断了又重建，接口跟着换。
    public init(interface: @escaping @Sendable () async throws -> LwIPInterface, resolve: Resolver? = nil) {
        self.interface = interface
        self.resolve = resolve
    }

    public func dial(host: String, port: Int, timeout: Duration) async throws -> CInt {
        guard let port = UInt16(exactly: port) else { throw LwIPDialError.invalidPort(port) }
        let address: IPv4Address
        if let literal = IPv4Address(host) {
            address = literal
        } else if let resolve {
            address = try await resolve(host)
        } else {
            throw LwIPDialError.unresolvedHost(host)
        }
        let interface = try await interface()
        do {
            return try await LwIPTCPBridge.connect(via: interface, to: address, port: port, timeout: timeout)
        } catch is LwIPTCPTimeout {
            throw SSHClientError.connectTimeout(timeout)
        }
    }
}

public enum LwIPDialError: Error, Sendable, Equatable {
    case invalidPort(Int)
    /// 主机名不是 IP 字面量、又没有隧道里的 DNS 可用。
    case unresolvedHost(String)
}
