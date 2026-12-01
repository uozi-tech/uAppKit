import Foundation
import NIOCore
import USSHTestServer
import XCTest
@_spi(uTermIntegration) @testable import USSHKit
@testable import UIPSecKit

/// P0：SSH 经「第一跳拨号器」走 lwIP 用户态 TCP（空隧道，不加密），确认管道本身没问题。
final class NullTunnelTests: XCTestCase {
    static let username = "tester"
    static let password = "hunter2"

    private func startServer(sftpRoot: URL? = nil) async throws -> SSHTestServer {
        var configuration = SSHTestServer.Configuration(
            authentication: SSHTestAuthentication(passwords: [Self.username: Self.password]),
            exec: .routes(["echo hello": .scripted(stdout: "hello\n")]),
            allowsDirectTCPIP: true
        )
        if let sftpRoot {
            configuration.serveSFTP(fileSystem: try SFTPLocalFileSystem(root: sftpRoot))
        }
        return try await SSHTestServer.start(configuration)
    }

    private static func connect(through tunnel: NullTunnel, port: Int = 22, jumpHost: SSHJumpHost? = nil,
                         timeout: Duration = .seconds(10)) async throws -> ConnectedClient {
        try await SSHClientFactory.connect(
            endpoint: SSHEndpoint(host: tunnel.serverAddress.description, port: port, username: Self.username,
                                  jumpHost: jumpHost,
                                  firstHop: SSHFirstHop(id: "null", dialer: tunnel.dialer())),
            credential: .password(Self.password),
            hostKeyStore: MemoryHostKeyStore(),
            hostKeyPolicy: .insecureAcceptAll,
            connectTimeout: timeout,
            approvalTimeout: .seconds(10),
            approver: { _ in true },
            legacyMemory: SSHLegacyEndpointMemory()
        )
    }

    func testExecThroughNullTunnel() async throws {
        let server = try await startServer()
        let tunnel = try await NullTunnel.make(upstreamPort: server.port)
        let client = try await Self.connect(through: tunnel)
        let output = try await client.exec("echo hello")
        XCTAssertEqual(output, "hello\n")
        XCTAssertGreaterThan(tunnel.packets.clientToServer, 3, "包真的经过了 lwIP")
        await client.close()
        try await waitForBridges(0, in: tunnel)
        await tunnel.tearDown()
        await server.stop()
    }

    func testTwoConnectionsShareOneInterface() async throws {
        let server = try await startServer()
        let tunnel = try await NullTunnel.make(upstreamPort: server.port)
        let a: ConnectedClient, b: ConnectedClient
        let started = ContinuousClock.now
        do {
            async let first = Self.connect(through: tunnel)
            async let second = Self.connect(through: tunnel)
            (a, b) = try await (first, second)
        } catch {
            XCTFail("两条并发连接失败：\(error)")
            await tunnel.tearDown()
            await server.stop()
            return
        }
        // 同时连两条要和连一条差不多快：慢到秒级说明丢了 SYN、在等 lwIP 3 秒的重传（监听队列太短时出过）。
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1))
        let outputs = try await (a.exec("echo hello"), b.exec("echo hello"))
        XCTAssertEqual(outputs.0, "hello\n")
        XCTAssertEqual(outputs.1, "hello\n")
        let live = try await tunnel.liveBridges()
        XCTAssertEqual(live, 4, "每条连接两端各一个桥（客户端 + 监听那头）")
        await a.close()
        await b.close()
        try await waitForBridges(0, in: tunnel)
        await tunnel.tearDown()
        await server.stop()
    }

    func testLargeSFTPRoundTripThroughNullTunnel() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("uipsec-sftp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try await startServer(sftpRoot: root)
        let tunnel = try await NullTunnel.make(upstreamPort: server.port)

        let session = try await SSHFileTransferSession.open(
            endpoint: SSHEndpoint(host: tunnel.serverAddress.description, port: 22, username: Self.username,
                                  firstHop: SSHFirstHop(id: "null", dialer: tunnel.dialer())),
            credential: .password(Self.password),
            hostKeyStore: MemoryHostKeyStore(), hostKeyPolicy: .insecureAcceptAll, approver: { _ in true })
        let content = Data((0..<(8 * 1024 * 1024 + 13)).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ $0 >> 11) })
        let local = root.appendingPathComponent("local-up.bin")
        try content.write(to: local)
        try await session.uploadAtomically(local, to: "/big.bin")
        let back = root.appendingPathComponent("local-down.bin")
        _ = try await session.download("/big.bin", to: back)
        XCTAssertEqual(try Data(contentsOf: back), content, "8 MB 经 lwIP 来回一字不差")
        await session.close()
        try await waitForBridges(0, in: tunnel)
        await tunnel.tearDown()
        await server.stop()
    }

    func testJumpHostUsesFirstHopOnlyForBastion() async throws {
        // 跳板机经隧道连；目标是本机真实地址，由跳板机的 direct-tcpip 去连（不走拨号器）。
        let bastion = try await startServer()
        let target = try await startServer()
        let tunnel = try await NullTunnel.make(upstreamPort: bastion.port)
        let client = try await SSHClientFactory.connect(
            endpoint: SSHEndpoint(host: target.host, port: target.port, username: Self.username,
                                  jumpHost: SSHJumpHost(host: tunnel.serverAddress.description, port: 22,
                                                        username: Self.username, credential: .password(Self.password)),
                                  firstHop: SSHFirstHop(id: "null", dialer: tunnel.dialer())),
            credential: .password(Self.password),
            hostKeyStore: MemoryHostKeyStore(), hostKeyPolicy: .insecureAcceptAll,
            connectTimeout: .seconds(10), approvalTimeout: .seconds(10), approver: { _ in true },
            legacyMemory: SSHLegacyEndpointMemory())
        let echoed = try await client.exec("echo hello")
        XCTAssertEqual(echoed, "hello\n")
        XCTAssertEqual(target.connectionCount, 1, "目标连上了（经跳板机）")
        XCTAssertEqual(bastion.connectionCount, 1, "跳板机经隧道连上")
        await client.close()
        await tunnel.tearDown()
        await bastion.stop()
        await target.stop()
    }

    func testNoListenerIsConnectFailed() async throws {
        let server = try await startServer()
        let tunnel = try await NullTunnel.make(upstreamPort: server.port)
        let started = ContinuousClock.now
        do {
            _ = try await Self.connect(through: tunnel, port: 2222)
            XCTFail("没有监听要失败")
        } catch SSHConnectionError.connectFailed {
        } catch {
            XCTFail("要归为 connectFailed，实际 \(error)")
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(3), "对端 RST，立刻失败")
        try await waitForBridges(0, in: tunnel)
        await tunnel.tearDown()
        await server.stop()
    }

    func testBlackholedTunnelTimesOut() async throws {
        let server = try await startServer()
        let tunnel = try await NullTunnel.make(upstreamPort: server.port)
        tunnel.dropClientToServer = true
        let started = ContinuousClock.now
        do {
            _ = try await Self.connect(through: tunnel, timeout: .seconds(2))
            XCTFail("黑洞要超时")
        } catch SSHConnectionError.connectFailed {
        } catch {
            XCTFail("要归为连接失败（超时），实际 \(error)")
        }
        let elapsed = ContinuousClock.now - started
        XCTAssertGreaterThanOrEqual(elapsed, .seconds(1.9))
        XCTAssertLessThan(elapsed, .seconds(4), "按 connectTimeout 到点失败")
        try await waitForBridges(0, in: tunnel)
        await tunnel.tearDown()
        await server.stop()
    }

    private func waitForBridges(_ expected: Int, in tunnel: NullTunnel, file: StaticString = #filePath,
                                line: UInt = #line) async throws {
        for _ in 0..<100 {
            if try await tunnel.liveBridges() == expected { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        let live = try await tunnel.liveBridges()
        XCTAssertEqual(live, expected, "lwIP 连接都收尾了", file: file, line: line)
    }
}
