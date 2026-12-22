import Foundation
import Logging
import NIOCore
import USSHCore

/// 进程里的隧道表：同一个 VPN（同一个 `key`）只建一条隧道，所有经它的连接共用；
/// 最后一条连接收尾 `idleTimeout` 后隧道自己断开，下次有人要时再建。
public actor IPSecTunnelRegistry {
    public static let shared = IPSecTunnelRegistry()

    private enum Entry {
        case establishing(Task<IPSecTunnel, any Error>)
        case ready(IPSecTunnel)
    }

    private var entries: [String: Entry] = [:]
    private let logger = Logger(label: "UIPSecKit.registry")

    public init() {}

    /// 经隧道 `key` 拨号的 `SSHDialer`。`key` 要能区分会影响协商的设置（例如 VPN 配置的 ID 加上它的修改时间）：
    /// 设置改了 key 就变，旧隧道空闲后自己断开。`configuration` 在需要新建隧道时才调（可以在这里读钥匙串）。
    public nonisolated func dialer(key: String, idleTimeout: Duration = .seconds(30),
                                   configuration: @escaping @Sendable () async throws -> IPSecConfiguration)
        -> LwIPTCPDialer {
        LwIPTCPDialer(interface: { [self] in
            try await interface(key: key, idleTimeout: idleTimeout, configuration: configuration)
        }, resolve: { [self] host in
            try await resolve(host, key: key, idleTimeout: idleTimeout, configuration: configuration)
        })
    }

    /// 取（必要时新建）`key` 的隧道。
    public func tunnel(key: String, idleTimeout: Duration = .seconds(30),
                       configuration: @escaping @Sendable () async throws -> IPSecConfiguration)
        async throws -> IPSecTunnel {
        switch entries[key] {
        case .ready(let tunnel):
            if !tunnel.isClosed { return tunnel }
            entries[key] = nil
        case .establishing(let task):
            return try await task.value
        case nil:
            break
        }
        let logger = logger
        let task = Task {
            try await IPSecTunnel.establish(try await configuration(), idleTimeout: idleTimeout, logger: logger)
        }
        entries[key] = .establishing(task)
        do {
            let tunnel = try await task.value
            entries[key] = .ready(tunnel)
            tunnel.closed.whenComplete { [weak self] _ in
                Task { await self?.forget(key: key, tunnel: tunnel) }
            }
            return tunnel
        } catch {
            if case .establishing = entries[key] { entries[key] = nil }
            throw error
        }
    }

    /// `key` 现在有没有建好的隧道（正在建的不算）：调用方据此分清接下来的拨号是复用旧隧道还是新建。
    public func hasEstablishedTunnel(key: String) -> Bool {
        if case .ready(let tunnel) = entries[key] { return !tunnel.isClosed }
        return false
    }

    /// 关掉 `key` 的隧道，前提是没有连接在用。返回 `true` 表示它已经不在了，下次拨号会新建。
    @discardableResult
    public func closeIfIdle(key: String) async -> Bool {
        guard case .ready(let tunnel) = entries[key] else { return entries[key] == nil }
        guard await tunnel.closeIfIdle() else { return false }
        forget(key: key, tunnel: tunnel)
        return true
    }

    /// 关掉所有没有连接在用的隧道（App 从后台回来、Mac 睡醒时）。
    public func closeIdleTunnels() async {
        for key in entries.keys { await closeIfIdle(key: key) }
    }

    /// 关掉全部隧道（App 退出、测试收尾）。
    public func closeAll() async {
        let current = entries
        entries = [:]
        for entry in current.values {
            switch entry {
            case .ready(let tunnel): await tunnel.close()
            case .establishing(let task): task.cancel()
            }
        }
    }

    private func forget(key: String, tunnel: IPSecTunnel) {
        if case .ready(let current) = entries[key], current === tunnel { entries[key] = nil }
    }

    private func interface(key: String, idleTimeout: Duration,
                           configuration: @escaping @Sendable () async throws -> IPSecConfiguration)
        async throws -> LwIPInterface {
        // 拿到的隧道可能恰好在这时空闲断开：换一条新的再试一次。
        for attempt in 0..<2 {
            let tunnel = try await tunnel(key: key, idleTimeout: idleTimeout, configuration: configuration)
            do {
                return try await tunnel.currentInterface()
            } catch where attempt == 0 && tunnel.isClosed {
                forget(key: key, tunnel: tunnel)
            }
        }
        throw IPSecError.deletedByPeer
    }

    /// 主机名先问 VPN 推下来的 DNS（内网名字只有它认识）；VPN 没推 DNS、或推的 DNS 不回话，退到系统解析。
    private func resolve(_ host: String, key: String, idleTimeout: Duration,
                         configuration: @escaping @Sendable () async throws -> IPSecConfiguration)
        async throws -> IPv4Address {
        let tunnel = try await tunnel(key: key, idleTimeout: idleTimeout, configuration: configuration)
        do {
            return try await tunnel.resolve(host)
        } catch let failure as LwIPDNSResolver.Failure where failure.reason == .nameError {
            throw LwIPDialError.unresolvedHost(host)
        } catch {
            logger.debug("隧道 DNS 解析 \(host) 失败（\(error)），改用系统解析")
        }
        return try await Self.systemResolve(host)
    }

    static func systemResolve(_ host: String) async throws -> IPv4Address {
        try await Task.detached {
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_STREAM
            var result: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &result) == 0, let result else {
                throw LwIPDialError.unresolvedHost(host)
            }
            defer { freeaddrinfo(result) }
            var cursor: UnsafeMutablePointer<addrinfo>? = result
            while let info = cursor {
                if info.pointee.ai_family == AF_INET, let address = info.pointee.ai_addr {
                    let v4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    return IPv4Address(UInt32(bigEndian: v4.sin_addr.s_addr))
                }
                cursor = info.pointee.ai_next
            }
            throw LwIPDialError.unresolvedHost(host)
        }.value
    }
}
