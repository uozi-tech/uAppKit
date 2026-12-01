import NIOCore

/// 自己负责「连到 `host:port`」这一段的拨号器（例如经 IPsec 隧道里的用户态 TCP），交回一条已经连上的流式 socket。
///
/// 设在 `SSHClient.Configuration.dialer` 上时，`SSHClient.connect(host:port:configuration:)` 不再自己建 TCP，
/// 而是调它拿到描述符、交给 NIO（`ClientBootstrap.withConnectedSocket`），之后的 SSH 握手与没有拨号器时一样。
/// 跳板机的内层连接（`jump(to:)`）走外层的 direct-tcpip 通道，不用拨号器。
public protocol SSHDialer: Sendable {
    /// 连到 `host:port`，返回已连接的流式 socket 描述符。描述符的所有权交给调用方（失败时由拨号器自己关掉）。
    ///
    /// 在 `timeout` 内连不上抛 `SSHClientError.connectTimeout`；任务取消抛 `CancellationError`；
    /// 其余失败抛什么都行，调用方包成 `SSHClientError.connectFailed`（实现 `LocalizedError` 的话，
    /// 它的文字会原样出现在面向用户的错误里）。
    func dial(host: String, port: Int, timeout: Duration) async throws -> CInt
}
