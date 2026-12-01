import Foundation
@_spi(uTermIntegration) import USSHKit

/// 测试用的主机密钥库：什么都不记，一律当没见过（配 `.insecureAcceptAll`）。
final class MemoryHostKeyStore: HostKeyStore, @unchecked Sendable {
    func verify(_ hostKey: SSHHostKey) async throws -> SSHHostKeyVerification { .unknown }
    func remember(_ hostKey: SSHHostKey) async throws {}
}
