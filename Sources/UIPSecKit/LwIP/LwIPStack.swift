import CLwIP
import Logging
import NIOCore
import NIOPosix

/// 进程里唯一的一份 lwIP 协议栈。
///
/// lwIP 的状态是全局的、不带锁（`NO_SYS=1`），所以所有隧道共用这一份、所有调用都在 `eventLoop` 这一条线程上。
/// 每条隧道是一个 `LwIPInterface`（netif），TCP 连接绑在各自的 netif 上，两个 VPN 网段重叠也不会串。
public final class LwIPStack: @unchecked Sendable {
    public static let shared = LwIPStack()

    /// lwIP 的线程。隧道的 IKE / ESP 也在这上面跑，免得包在线程之间来回倒。
    public let eventLoop: any EventLoop
    let group: MultiThreadedEventLoopGroup
    nonisolated(unsafe) static var logger = Logger(label: "UIPSecKit.lwIP")

    private init() {
        group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        eventLoop = group.next()
        let loop = eventLoop
        try! loop.submit {
            clwip_set_assert_handler { message, file, line in
                let text = message.map { String(cString: $0) } ?? "?"
                let path = file.map { String(cString: $0) } ?? "?"
                LwIPStack.logger.error("lwIP 断言失败：\(text) (\(path):\(line))")
            }
            lwip_init()
        }.wait()
        // lwIP 的 TCP 重传、延迟确认等定时器（TCP_TMR_INTERVAL 是 250ms，查得勤一点不出错）。
        _ = loop.scheduleRepeatedTask(initialDelay: .milliseconds(50), delay: .milliseconds(50)) { _ in
            sys_check_timeouts()
        }
    }

    /// 在 lwIP 线程上执行并等结果。
    func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await eventLoop.submit(body).get()
    }
}

extension err_t {
    static let ok = err_t(ERR_OK.rawValue)
}

/// lwIP 返回的错误码。
public struct LwIPError: Error, Sendable, CustomStringConvertible {
    public let code: Int8
    public let operation: String

    init(_ code: err_t, _ operation: String) {
        self.code = code
        self.operation = operation
    }

    /// 对端回了 RST（端口没人听）：包走到了对端，路是通的。
    public var isConnectionReset: Bool { code == Int8(ERR_RST.rawValue) }

    public var description: String { "\(operation): \(Self.name(code))" }

    /// lwIP 的 err_enum_t（lwip_strerr 只在 LWIP_DEBUG 下有）。
    static func name(_ code: Int8) -> String {
        switch Int32(code) {
        case ERR_MEM.rawValue: "out of memory"
        case ERR_BUF.rawValue: "buffer error"
        case ERR_TIMEOUT.rawValue: "timeout"
        case ERR_RTE.rawValue: "routing problem"
        case ERR_INPROGRESS.rawValue: "operation in progress"
        case ERR_VAL.rawValue: "illegal value"
        case ERR_WOULDBLOCK.rawValue: "operation would block"
        case ERR_USE.rawValue: "address in use"
        case ERR_ALREADY.rawValue: "already connecting"
        case ERR_ISCONN.rawValue: "already connected"
        case ERR_CONN.rawValue: "not connected"
        case ERR_IF.rawValue: "low-level netif error"
        case ERR_ABRT.rawValue: "connection aborted"
        case ERR_RST.rawValue: "connection reset"
        case ERR_CLSD.rawValue: "connection closed"
        case ERR_ARG.rawValue: "illegal argument"
        default: "err \(code)"
        }
    }
}
