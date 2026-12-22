import Darwin
import Foundation
import NIOCore
import XCTest
@_spi(uTermIntegration) @testable import USSHKit
@testable import UIPSecKit

/// 和真的 strongSwan 网关互通（`Tools/ipsec-e2e/run.sh` 起 Docker 再跑；默认跳过）。
///
/// 网关只在内网（172.30.0.0/24）放了一台 sshd（172.30.0.10，`sshd.corp.test`），本机直接连不到，只能经隧道。
final class IPSecInteropTests: XCTestCase {
    private struct Environment {
        var host: String
        var ikePort: Int
        var nattPort: Int
    }

    private func environment() throws -> Environment {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["UIPSEC_E2E_HOST"] else { throw XCTSkip("没设 UIPSEC_E2E_HOST（用 Tools/ipsec-e2e/run.sh 跑）") }
        return Environment(host: host, ikePort: Int(env["UIPSEC_E2E_IKE_PORT"] ?? "") ?? 500,
                           nattPort: Int(env["UIPSEC_E2E_NATT_PORT"] ?? "") ?? 4500)
    }

    private func configuration(id: String = "client@test", secret: String = "uipsec-test-secret",
                               remoteID: String? = "vpn.test") throws -> IKEv2SessionConfiguration {
        let env = try environment()
        var configuration = IKEv2SessionConfiguration(
            server: try SocketAddress(ipAddress: env.host, port: env.ikePort),
            localID: IKEv2Identification(text: id), remoteID: remoteID.map(IKEv2Identification.init(text:)),
            authentication: .presharedKey(Array(secret.utf8)))
        configuration.natTraversalPort = env.nattPort
        configuration.initialRetransmit = .milliseconds(500)
        configuration.retransmitCount = 3
        return configuration
    }

    private func connect(host: String, dialer: some SSHDialer, id: String) async throws -> ConnectedClient {
        try await SSHClientFactory.connect(
            endpoint: SSHEndpoint(host: host, port: 22, username: "tester",
                                  firstHop: SSHFirstHop(id: id, dialer: dialer)),
            credential: .password("tester-pass"),
            hostKeyStore: MemoryHostKeyStore(),
            hostKeyPolicy: .insecureAcceptAll,
            connectTimeout: .seconds(15),
            approvalTimeout: .seconds(10),
            approver: { _ in true },
            legacyMemory: SSHLegacyEndpointMemory()
        )
    }

    func testPresharedKeyTunnelCarriesSSH() async throws {
        let tunnel = try await IPSecTunnel.establish(try configuration())
        let maybeParameters = await tunnel.parameters
        let parameters = try XCTUnwrap(maybeParameters)
        XCTAssertEqual(parameters.virtualAddress.value & 0xFFFF_FF00, IPv4Address(10, 99, 0, 0).value)
        XCTAssertEqual(parameters.dnsServers, [IPv4Address(172, 30, 0, 2)])

        let dialer = LwIPTCPDialer(interface: { try await tunnel.currentInterface() }, resolve: { try await tunnel.resolve($0) })
        let client = try await connect(host: "172.30.0.10", dialer: dialer, id: "e2e")
        let output = try await client.exec("hostname -I; echo $SSH_CLIENT")
        XCTAssertTrue(output.contains("172.30.0.10"), output)
        // 网关做了 MASQUERADE，sshd 看到的来源是网关的内网口。
        XCTAssertTrue(output.contains("172.30.0.2"), output)

        // 隧道里的 DNS：名字只有内网的 dnsmasq 认识。
        let resolved = try await tunnel.resolve("sshd.corp.test")
        XCTAssertEqual(resolved, IPv4Address(172, 30, 0, 10))
        let byName = try await connect(host: "sshd.corp.test", dialer: dialer, id: "e2e")

        // 大一点的数据：16 MiB 从内网经隧道下来，顺便量一下吞吐。
        let started = ContinuousClock.now
        let big = try await byName.target.executeCommand("head -c 16777216 /dev/urandom")
        let elapsed = (ContinuousClock.now - started) / .seconds(1)
        XCTAssertEqual(big.readableBytes, 16_777_216)
        print("[ipsec-e2e] 16 MiB 下行 \(String(format: "%.2f", elapsed)) 秒，\(String(format: "%.1f", 16 / elapsed)) MiB/s")

        await client.close()
        await byName.close()
        await tunnel.close()
        XCTAssertTrue(tunnel.isClosed)
    }

    func testWrongSecretFailsWithAuthenticationError() async throws {
        do {
            _ = try await IPSecTunnel.establish(try configuration(secret: "wrong"), timeout: .seconds(15))
            XCTFail("密钥错了还连上了")
        } catch let error as IPSecError {
            XCTAssertEqual(error, .authenticationFailed)
        }
    }

    func testUnexpectedServerIdentityIsRejected() async throws {
        do {
            _ = try await IPSecTunnel.establish(try configuration(remoteID: "other.test"), timeout: .seconds(15))
            XCTFail("服务器身份不对还连上了")
        } catch let error as IPSecError {
            // strongSwan 找不到 IDr 对应的配置时直接回 AUTHENTICATION_FAILED。
            XCTAssertTrue([.authenticationFailed, .peerIdentityMismatch(expected: "other.test", actual: "vpn.test")]
                .contains(error), "\(error)")
        }
    }

    /// 服务器每 10 秒重协商 CHILD SA、20 秒重协商 IKE SA、5 秒做一次存活检测：40 秒里连接一直能用。
    func testSurvivesServerInitiatedRekeys() async throws {
        let tunnel = try await IPSecTunnel.establish(try configuration(id: "rekey@test"))
        let dialer = LwIPTCPDialer(interface: { try await tunnel.currentInterface() })
        let client = try await connect(host: "172.30.0.10", dialer: dialer, id: "rekey")
        let started = ContinuousClock.now
        var rounds = 0
        while ContinuousClock.now - started < .seconds(45) {
            let output = try await client.exec("echo round-\(rounds)")
            XCTAssertEqual(output, "round-\(rounds)\n")
            rounds += 1
            try await Task.sleep(for: .seconds(3))
        }
        XCTAssertGreaterThanOrEqual(tunnel.installedChildSACount, 4, "服务器每 10 秒重协商 CHILD SA")
        // 新连接也要能建（用的是重协商出来的 SA）。
        let second = try await connect(host: "172.30.0.10", dialer: dialer, id: "rekey")
        let ok = try await second.exec("echo ok")
        XCTAssertEqual(ok, "ok\n")
        XCTAssertFalse(tunnel.isClosed)
        await second.close()
        await client.close()
        await tunnel.close()
    }

    /// 同一个 key 共用一条隧道；最后一条连接关掉、空闲时间到了就断开，再要时重建。
    func testRegistrySharesAndClosesWhenIdle() async throws {
        let registry = IPSecTunnelRegistry()
        let configuration = try configuration()
        let dialer = registry.dialer(key: "e2e", idleTimeout: .seconds(2)) { .ikev2(configuration) }
        let a = try await connect(host: "sshd.corp.test", dialer: dialer, id: "reg")
        let b = try await connect(host: "172.30.0.10", dialer: dialer, id: "reg")
        let tunnel = try await registry.tunnel(key: "e2e") { .ikev2(configuration) }
        let outA = try await a.exec("echo a")
        XCTAssertEqual(outA, "a\n")
        let outB = try await b.exec("echo b")
        XCTAssertEqual(outB, "b\n")
        await a.close()
        try await Task.sleep(for: .seconds(3))
        XCTAssertFalse(tunnel.isClosed, "还有一条连接")
        await b.close()
        for _ in 0..<50 where !tunnel.isClosed { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(tunnel.isClosed, "最后一条连接关了，空闲 2 秒后断开")
        let c = try await connect(host: "172.30.0.10", dialer: dialer, id: "reg")
        let outC = try await c.exec("echo c")
        XCTAssertEqual(outC, "c\n")
        let rebuilt = try await registry.tunnel(key: "e2e") { .ikev2(configuration) }
        XCTAssertFalse(rebuilt === tunnel)
        await c.close()
        await registry.closeAll()
    }

    /// 系统把 UDP socket 收走（iOS 挂起 App、切网络时发送出错）：隧道立刻结束，下一次拨号直接新建，
    /// 不会拿着死隧道等到握手超时。
    func testLosingTheSocketClosesTheTunnelAndNextDialRebuilds() async throws {
        let registry = IPSecTunnelRegistry()
        let configuration = try configuration()
        let dialer = registry.dialer(key: "socket", idleTimeout: .seconds(60)) { .ikev2(configuration) }
        let client = try await connect(host: "172.30.0.10", dialer: dialer, id: "socket")
        let tunnel = try await registry.tunnel(key: "socket") { .ikev2(configuration) }

        await tunnel.dropSocketForTesting()
        let reason = try await tunnel.closed.get()
        XCTAssertEqual(reason, .deadPeer)
        XCTAssertTrue(tunnel.isClosed)
        let stillEstablished = await registry.hasEstablishedTunnel(key: "socket")
        XCTAssertFalse(stillEstablished)

        let fd = try await dialer.dial(host: "172.30.0.10", port: 22, timeout: .seconds(4))
        Darwin.close(fd)
        await client.close()
        await registry.closeAll()
    }

    /// `closeIdleTunnels` 只关没人用的：有连接在用的隧道不动，那条连接照常能用。
    func testCloseIdleTunnelsSparesTunnelsInUse() async throws {
        let registry = IPSecTunnelRegistry()
        let configuration = try configuration()
        let dialer = registry.dialer(key: "idle", idleTimeout: .seconds(60)) { .ikev2(configuration) }
        let client = try await connect(host: "172.30.0.10", dialer: dialer, id: "idle")
        let tunnel = try await registry.tunnel(key: "idle") { .ikev2(configuration) }

        await registry.closeIdleTunnels()
        XCTAssertFalse(tunnel.isClosed)
        let output = try await client.exec("echo alive")
        XCTAssertEqual(output, "alive\n")

        await client.close()
        for _ in 0..<50 where await !registry.closeIfIdle(key: "idle") { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(tunnel.isClosed)
        let established = await registry.hasEstablishedTunnel(key: "idle")
        XCTAssertFalse(established)
        await registry.closeAll()
    }

    /// 端口没人听时对端回 RST：和「包到不了」（超时）分得开。
    func testRefusedPortIsReportedAsConnectionReset() async throws {
        let registry = IPSecTunnelRegistry()
        let configuration = try configuration()
        let dialer = registry.dialer(key: "refused") { .ikev2(configuration) }
        do {
            Darwin.close(try await dialer.dial(host: "172.30.0.10", port: 2222, timeout: .seconds(4)))
            XCTFail("没人听的端口连上了")
        } catch let error as LwIPError {
            XCTAssertTrue(error.isConnectionReset, "\(error)")
        }
        await registry.closeAll()
    }

    /// 网关重启（隧道状态全丢）：存活检测发现对端没了、隧道结束；下次连接经注册表重建。
    func testGatewayRestartIsDetectedAndRebuilt() async throws {
        guard let compose = ProcessInfo.processInfo.environment["UIPSEC_E2E_COMPOSE"] else {
            throw XCTSkip("没设 UIPSEC_E2E_COMPOSE（重启网关要用）")
        }
        var configuration = try configuration()
        configuration.deadPeerInterval = .seconds(2)
        let fast = configuration
        let registry = IPSecTunnelRegistry()
        let dialer = registry.dialer(key: "restart", idleTimeout: .seconds(60)) { .ikev2(fast) }
        let client = try await connect(host: "172.30.0.10", dialer: dialer, id: "restart")
        let tunnel = try await registry.tunnel(key: "restart") { .ikev2(fast) }
        let outBefore = try await client.exec("echo before")
        XCTAssertEqual(outBefore, "before\n")

        let restart = Process()
        restart.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        restart.arguments = ["docker", "compose", "-f", compose, "restart", "-t", "0", "gateway"]
        try restart.run()
        restart.waitUntilExit()
        XCTAssertEqual(restart.terminationStatus, 0)

        for _ in 0..<200 where !tunnel.isClosed { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(tunnel.isClosed, "存活检测应当发现网关没了")
        let reason = try await tunnel.closed.get()
        XCTAssertEqual(reason, .deadPeer)
        await client.close()

        // 网关的 swanctl 要一点时间加载配置。
        var rebuilt: ConnectedClient?
        for _ in 0..<20 where rebuilt == nil {
            rebuilt = try? await connect(host: "sshd.corp.test", dialer: dialer, id: "restart")
            if rebuilt == nil { try await Task.sleep(for: .milliseconds(500)) }
        }
        let again = try XCTUnwrap(rebuilt, "重启后重建隧道失败")
        let outAfter = try await again.exec("echo after")
        XCTAssertEqual(outAfter, "after\n")
        await again.close()
        await registry.closeAll()
    }

    // MARK: - 证书与 EAP（P2）

    private func pki(_ name: String) throws -> Data {
        guard let directory = ProcessInfo.processInfo.environment["UIPSEC_E2E_PKI"] else {
            throw XCTSkip("没设 UIPSEC_E2E_PKI（Tools/ipsec-e2e/run.sh 会生成证书）")
        }
        return try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(name))
    }

    private func trustingTestCA(approve: (@Sendable (IKEv2CertificateProblem) async -> Bool)? = nil) throws -> IKEv2ServerTrust {
        IKEv2ServerTrust(anchors: [Array(try pki("ca.der"))], approve: approve)
    }

    private func exerciseTunnel(_ configuration: IKEv2SessionConfiguration, id: String) async throws {
        let tunnel = try await IPSecTunnel.establish(configuration)
        let dialer = LwIPTCPDialer(interface: { try await tunnel.currentInterface() }, resolve: { try await tunnel.resolve($0) })
        let client = try await connect(host: "sshd.corp.test", dialer: dialer, id: id)
        let output = try await client.exec("echo \(id)")
        XCTAssertEqual(output, "\(id)\n")
        await client.close()
        await tunnel.close()
    }

    func testEAPMSCHAPv2() async throws {
        var configuration = try configuration(id: "eap-user@test")
        configuration.authentication = .eapMSCHAPv2(username: "alice", password: "alice-pass")
        configuration.serverTrust = try trustingTestCA()
        try await exerciseTunnel(configuration, id: "eap")
    }

    func testEAPWrongPasswordFails() async throws {
        var configuration = try configuration(id: "eap-user@test")
        configuration.authentication = .eapMSCHAPv2(username: "alice", password: "nope")
        configuration.serverTrust = try trustingTestCA()
        do {
            _ = try await IPSecTunnel.establish(configuration, timeout: .seconds(15))
            XCTFail("密码错了还连上了")
        } catch let error as IPSecError {
            XCTAssertEqual(error, .eapFailed)
        }
    }

    /// 拨号网关：网关 PSK + 用户 EAP-MSCHAPv2（FortiClient 的填法）。
    private func dialupConfiguration(password: String = "alice-pass",
                                     gatewaySecret: String = "dialup-gateway-secret") throws -> IKEv2SessionConfiguration {
        var configuration = try configuration(id: "dialup@test")
        configuration.authentication = .eapMSCHAPv2(username: "alice", password: password,
                                                    serverSharedSecret: Array(gatewaySecret.utf8))
        return configuration
    }

    func testDialupGatewayPresharedKeyWithEAP() async throws {
        try await exerciseTunnel(try dialupConfiguration(), id: "dialup")
    }

    func testDialupWrongPasswordFails() async throws {
        do {
            _ = try await IPSecTunnel.establish(try dialupConfiguration(password: "nope"), timeout: .seconds(15))
            XCTFail("密码错了还连上了")
        } catch let error as IPSecError {
            XCTAssertEqual(error, .eapFailed)
        }
    }

    func testDialupWrongGatewaySecretFails() async throws {
        do {
            _ = try await IPSecTunnel.establish(try dialupConfiguration(gatewaySecret: "wrong"), timeout: .seconds(15))
            XCTFail("网关的预共享密钥不对还连上了")
        } catch let error as IPSecError {
            XCTAssertEqual(error, .peerAuthenticationFailed)
        }
    }

    func testClientCertificate() async throws {
        let identity = try IKEv2ClientIdentity.pkcs12(try pki("client.p12"), password: "p12-pass")
        XCTAssertEqual(identity.certificates.count, 1, "根 CA 不随客户端证书发出去")
        let dn = try XCTUnwrap(identity.distinguishedName)
        XCTAssertEqual(dn.displayText, "O=uTerm Test, CN=client-cert")
        var configuration = try configuration()
        configuration.localID = dn
        configuration.authentication = .certificate(identity)
        configuration.serverTrust = try trustingTestCA()
        try await exerciseTunnel(configuration, id: "cert")
    }

    func testWrongP12PasswordIsReported() throws {
        // 先读文件：没设证书目录时 `pki` 抛的 XCTSkip 不能被下面的断言当成「导入出错」吞掉。
        let p12 = try pki("client.p12")
        XCTAssertThrowsError(try IKEv2ClientIdentity.pkcs12(p12, password: "wrong")) {
            XCTAssertEqual($0 as? IKEv2ClientIdentity.ImportError, .wrongPassword)
        }
    }

    /// 不认识的 CA：没有询问回调就失败；回调同意就连；回调拿到的是叶子证书的指纹，记下来下次直接放行。
    func testUntrustedServerCertificate() async throws {
        var configuration = try configuration(id: "eap-user@test")
        configuration.authentication = .eapMSCHAPv2(username: "alice", password: "alice-pass")
        var problem: IKEv2CertificateProblem?
        do {
            _ = try await IPSecTunnel.establish(configuration, timeout: .seconds(15))
            XCTFail("不受信任的证书没拦住")
        } catch IPSecError.serverCertificateRejected(let reported) {
            problem = reported
        }
        let reported = try XCTUnwrap(problem)
        XCTAssertNotNil(reported.untrustedReason)
        XCTAssertNil(reported.expectedName, "名字是对的")
        XCTAssertEqual(reported.names, ["vpn.test"])

        let asked = AskCounter()
        configuration.serverTrust = IKEv2ServerTrust(approve: { problem in
            await asked.increment()
            return problem.fingerprint == reported.fingerprint
        })
        try await exerciseTunnel(configuration, id: "approved")
        let afterApprove = await asked.count
        XCTAssertEqual(afterApprove, 1)

        configuration.serverTrust = IKEv2ServerTrust(pinnedFingerprints: [reported.fingerprint], approve: { _ in
            await asked.increment()
            return false
        })
        try await exerciseTunnel(configuration, id: "pinned")
        let afterPin = await asked.count
        XCTAssertEqual(afterPin, 1, "钉住的指纹不再问")
    }

    /// 证书可信，但上面的名字不是要连的那个。
    func testServerNameMismatchIsReported() async throws {
        var configuration = try configuration(id: "eap-user@test", remoteID: nil)
        configuration.serverName = "other.example"
        configuration.authentication = .eapMSCHAPv2(username: "alice", password: "alice-pass")
        configuration.serverTrust = try trustingTestCA()
        do {
            _ = try await IPSecTunnel.establish(configuration, timeout: .seconds(15))
            XCTFail("名字不对没拦住")
        } catch IPSecError.serverCertificateRejected(let problem) {
            XCTAssertNil(problem.untrustedReason)
            XCTAssertEqual(problem.expectedName, "other.example")
        }
    }

    // MARK: - Cisco IPSec（IKEv1，P3）

    private func ikev1(mode: IKEv1SessionConfiguration.Mode = .aggressive, id: IKEv2Identification,
                       secret: String, xauth: IKEv1SessionConfiguration.XAuth? = nil) throws -> IKEv1SessionConfiguration {
        let env = try environment()
        var configuration = IKEv1SessionConfiguration(server: try SocketAddress(ipAddress: env.host, port: env.ikePort),
                                                      localID: id, presharedKey: Array(secret.utf8), xauth: xauth)
        configuration.mode = mode
        configuration.natTraversalPort = env.nattPort
        configuration.initialRetransmit = .milliseconds(500)
        configuration.retransmitCount = 3
        return configuration
    }

    private var groupID: IKEv2Identification { IKEv2Identification(type: IKEv2Identification.keyID, data: Array("uterm-group".utf8)) }

    /// 组名 + 组密码 + XAuth；服务器每 10 秒重协商 ESP SA、5 秒一次存活检测，30 秒里连接一直能用。
    func testCiscoAggressiveModeWithXAuth() async throws {
        let configuration = try ikev1(id: groupID, secret: "cisco-group-secret",
                                      xauth: .init(username: "bob", password: "bob-pass"))
        let tunnel = try await IPSecTunnel.establish(.ikev1(configuration))
        let maybeParameters = await tunnel.parameters
        let parameters = try XCTUnwrap(maybeParameters)
        XCTAssertEqual(parameters.virtualAddress.value & 0xFFFF_FF00, IPv4Address(10, 99, 0, 0).value)
        XCTAssertEqual(parameters.dnsServers, [IPv4Address(172, 30, 0, 2)])
        let dialer = LwIPTCPDialer(interface: { try await tunnel.currentInterface() }, resolve: { try await tunnel.resolve($0) })
        let client = try await connect(host: "sshd.corp.test", dialer: dialer, id: "cisco")
        let started = ContinuousClock.now
        var rounds = 0
        while ContinuousClock.now - started < .seconds(30) {
            let output = try await client.exec("echo cisco-\(rounds)")
            XCTAssertEqual(output, "cisco-\(rounds)\n")
            rounds += 1
            try await Task.sleep(for: .seconds(3))
        }
        let big = try await client.target.executeCommand("head -c 4194304 /dev/urandom")
        XCTAssertEqual(big.readableBytes, 4_194_304)
        XCTAssertFalse(tunnel.isClosed)
        XCTAssertGreaterThanOrEqual(tunnel.installedChildSACount, 3, "服务器每 10 秒重协商一次")
        await client.close()
        await tunnel.close()
    }

    func testCiscoWrongGroupSecretFails() async throws {
        let configuration = try ikev1(id: groupID, secret: "wrong", xauth: .init(username: "bob", password: "bob-pass"))
        do {
            _ = try await IPSecTunnel.establish(.ikev1(configuration), timeout: .seconds(20))
            XCTFail("组密码错了还连上了")
        } catch let error as IPSecError {
            XCTAssertEqual(error, .authenticationFailed)
        }
    }

    func testCiscoWrongXAuthPasswordFails() async throws {
        let configuration = try ikev1(id: groupID, secret: "cisco-group-secret",
                                      xauth: .init(username: "bob", password: "wrong"))
        do {
            _ = try await IPSecTunnel.establish(.ikev1(configuration), timeout: .seconds(20))
            XCTFail("XAuth 密码错了还连上了")
        } catch let error as IPSecError {
            XCTAssertEqual(error, .authenticationFailed)
        }
    }

    func testIKEv1MainMode() async throws {
        var configuration = try ikev1(mode: .main, id: IKEv2Identification(text: "main@test"), secret: "main-mode-secret")
        // 客户端也重协商一次（20 秒的寿命，17 秒时换）。
        configuration.childLifetime = .seconds(20)
        let tunnel = try await IPSecTunnel.establish(.ikev1(configuration))
        let dialer = LwIPTCPDialer(interface: { try await tunnel.currentInterface() })
        let client = try await connect(host: "172.30.0.10", dialer: dialer, id: "main")
        for round in 0..<8 {
            let output = try await client.exec("echo main-\(round)")
            XCTAssertEqual(output, "main-\(round)\n")
            try await Task.sleep(for: .seconds(3))
        }
        XCTAssertGreaterThanOrEqual(tunnel.installedChildSACount, 2, "客户端 17 秒时自己重协商")
        await client.close()
        await tunnel.close()
    }
}

private actor AskCounter {
    var count = 0
    func increment() { count += 1 }
}
