import Crypto
import Foundation
import Security
import Logging
import NIOCore

/// IKEv2 的认证方式（这一端怎么证明自己）。
public enum IKEv2Authentication: Sendable {
    /// 预共享密钥（AUTH 方法 2）。服务器通常也用同一个密钥证明自己。
    case presharedKey([UInt8])
    /// 客户端证书签名（RFC 7427）。服务器用证书证明自己。
    case certificate(IKEv2ClientIdentity)
    /// 用户名 + 密码（EAP-MSCHAPv2）。服务器先证明自己：`serverSharedSecret` 为 nil 时用证书，
    /// 给了就用这个预共享密钥（FortiGate / FortiClient 那种拨号网关：网关 PSK + 用户 EAP）。
    case eapMSCHAPv2(username: String, password: String, serverSharedSecret: [UInt8]? = nil)
}

/// 一条 IKEv2 隧道的协商参数。
public struct IKEv2SessionConfiguration: Sendable {
    /// 服务器地址（已解析）与 IKE 端口（通常 500）。
    public var server: SocketAddress
    /// NAT-T 端口（通常 4500；测试里映射到别的端口时改它）。
    public var natTraversalPort: Int = 4500
    public var localID: IKEv2Identification
    /// 设了就在 IKE_AUTH 里带 IDr 请求、并核对服务器回的 IDr。
    public var remoteID: IKEv2Identification?
    public var authentication: IKEv2Authentication
    /// 服务器用证书证明自己时怎么信它。
    public var serverTrust = IKEv2ServerTrust()
    /// 没设 `remoteID` 时，服务器证书上要有这个名字（用户填的服务器地址）。
    public var serverName: String?
    /// 单次请求的重传：第 n 次等 `initialRetransmit × 2^n`，共 `retransmitCount` 次后判定没有回应。
    public var initialRetransmit: TimeAmount = .milliseconds(1000)
    public var retransmitCount: Int = 5
    /// 这么久没收到对端任何东西就发一次存活检测（空的 INFORMATIONAL）。
    public var deadPeerInterval: TimeAmount = .seconds(30)

    public init(server: SocketAddress, localID: IKEv2Identification, remoteID: IKEv2Identification? = nil,
                authentication: IKEv2Authentication) {
        self.server = server
        self.localID = localID
        self.remoteID = remoteID
        self.authentication = authentication
    }
}

/// 协商好的隧道内层参数。
public struct IPSecTunnelParameters: Sendable, Equatable {
    public var virtualAddress: IPv4Address
    public var dnsServers: [IPv4Address]
    /// 服务器那一侧放行的网段（TSr）。
    public var remoteSelectors: [TrafficSelector]
}

/// IKEv2 发起方（RFC 7296）：IKE_SA_INIT → IKE_AUTH 建 IKE SA 与第一个 CHILD SA；之后回应服务器的存活检测、
/// CHILD SA / IKE SA 重协商与删除，自己定期做存活检测。全部在 `eventLoop`（lwIP 线程）上跑。
///
/// 为了让 ESP 一律走 UDP 4500（App 没有原始套接字发不了裸 ESP），NAT_DETECTION_SOURCE_IP 故意填随机值，
/// 服务器就认为我们在 NAT 后面（strongSwan 的 `encap=yes` 是同一个办法）。
final class IKEv2Session: IPSecKeyExchange, @unchecked Sendable {  // 只在 eventLoop 上用
    typealias Event = IPSecKeyExchangeEvent

    private let configuration: IKEv2SessionConfiguration
    private let eventLoop: any EventLoop
    /// 发一个 IKE 报文；`natt` 为 true 时走 4500（调用方加 4 字节 non-ESP marker）。
    private let send: ([UInt8], _ natt: Bool) -> Void
    private let events: (Event) -> Void
    private let logger: Logger

    // IKE SA 状态
    private var spiI = UInt64.random(in: 1 ... .max)
    private var spiR: UInt64 = 0
    /// 当前 IKE SA 里我们是不是原始发起方（服务器重协商 IKE SA 之后，新 SA 的原始发起方是服务器）。
    private var originalInitiator = true
    private var keys: IKESAKeys?
    private var natt = false
    private var nextRequestID: UInt32 = 0
    private var expectedPeerRequestID: UInt32 = 0
    private var lastResponse: (id: UInt32, bytes: [UInt8])?
    private var pending: PendingRequest?
    private var phase: Phase = .idle
    private var lastHeardFromPeer = NIODeadline.now()
    private var dpdTask: RepeatedTask?
    /// IKE_SA_INIT 里猜错 KE 组之后改用的组。
    private var dhGroup = IKEv2Proposals.dhPreference[0]
    private var cookie: [UInt8]?
    /// 服务器重协商 IKE SA 后的旧 SA：还要用它回服务器随后发来的 DELETE（不回的话它会一直重发）。
    private var retired: RetiredSA?

    private struct RetiredSA {
        var spiI: UInt64
        var spiR: UInt64
        var originalInitiator: Bool
        var keys: IKESAKeys
        var lastResponse: (id: UInt32, bytes: [UInt8])?
    }

    /// 入方向 SPI → CHILD SA 的协商结果（删除、重协商时要找到）。
    private var childSAs: [UInt32: ChildSARecord] = [:]

    private enum Phase {
        case idle
        case initSent(InitState)
        case authSent(AuthState)
        case established
        case closing
        case terminated
    }

    private struct InitState {
        var keyPair: any DHKeyPair
        var nonce: [UInt8]
        var request: [UInt8]
    }

    private struct AuthState {
        var nonceI: [UInt8]
        var nonceR: [UInt8]
        var initRequest: [UInt8]
        var initResponse: [UInt8]
        var childSPI: UInt32
        /// 服务器已经用证书或 PSK 证明了自己（EAP 的第一轮回复里）。
        var serverAuthenticated = false
        /// 第一轮回复里的 IDr（EAP 最后一轮回复不再带）。
        var peerID: IKEv2Identification?
        var eap = EAPState()

        /// 我们签的：IKE_SA_INIT 请求 | Nr | prf(SK_pi, IDi)。
        func ourOctets(_ keys: IKESAKeys, id: IKEv2Identification) -> [UInt8] {
            initRequest + nonceR + keys.suite.prf(key: keys.skPi, data: id.body)
        }

        /// 服务器签的：IKE_SA_INIT 回复 | Ni | prf(SK_pr, IDr)。
        func peerOctets(_ keys: IKESAKeys, id: IKEv2Identification) -> [UInt8] {
            initResponse + nonceI + keys.suite.prf(key: keys.skPr, data: id.body)
        }
    }

    struct EAPState {
        var msk: [UInt8]?
        var expectedAuthenticatorResponse: String?
        var mskCandidate: [UInt8]?
        /// 已核对过服务器 MSCHAPv2 Success 里的 S=（双向认证）；没核过不接受 EAP-Success。
        var authenticatorVerified = false
        var nakSent = false
    }

    private struct ChildSARecord {
        var outboundSPI: UInt32
    }

    private struct PendingRequest {
        var messageID: UInt32
        var bytes: [UInt8]
        var attempt: Int
        var timer: Scheduled<Void>?
        var handler: (IKEv2Header, [IKEv2Payload], [UInt8]) throws -> Void
    }

    init(configuration: IKEv2SessionConfiguration, eventLoop: any EventLoop, logger: Logger,
         send: @escaping ([UInt8], _ natt: Bool) -> Void, events: @escaping (Event) -> Void) {
        self.configuration = configuration
        self.eventLoop = eventLoop
        self.logger = logger
        self.send = send
        self.events = events
    }

    // MARK: - 建立

    func start() {
        eventLoop.preconditionInEventLoop()
        sendInit()
    }

    private func sendInit() {
        let keyPair = dhGroup.makeKeyPair()
        let nonce = randomBytes(32)
        var payloads: [IKEv2Payload] = []
        if let cookie { payloads.append(.notify(IKEv2Notify(type: IKEv2NotifyType.cookie, data: cookie))) }
        payloads += [
            .sa(IKEv2Proposals.ike(dhGroups: [dhGroup] + IKEv2Proposals.dhPreference.filter { $0 != dhGroup })),
            .ke(group: dhGroup.rawValue, data: keyPair.publicValue),
            .nonce(nonce),
            .notify(IKEv2Notify(type: IKEv2NotifyType.natDetectionSourceIP, data: randomBytes(20))),
            .notify(IKEv2Notify(type: IKEv2NotifyType.natDetectionDestinationIP,
                                data: natHash(spiI: spiI, spiR: 0, address: configuration.server))),
            // RFC 7427：我们能核 SHA-256 / 384 / 512 的签名（服务器据此用方法 14）。
            .notify(IKEv2Notify(type: IKEv2NotifyType.signatureHashAlgorithms, data: [0, 2, 0, 3, 0, 4])),
        ]
        let header = IKEv2Header(initiatorSPI: spiI, responderSPI: 0, exchange: .ikeSAInit,
                                 flags: IKEv2Header.flagInitiator, messageID: 0)
        let bytes = IKEv2Message.encode(header: header, payloads: payloads)
        phase = .initSent(InitState(keyPair: keyPair, nonce: nonce, request: bytes))
        nextRequestID = 1
        transmit(messageID: 0, bytes: bytes) { [self] header, payloads, raw in
            try handleInitResponse(header: header, payloads: payloads, raw: raw)
        }
    }

    private func handleInitResponse(header: IKEv2Header, payloads: [IKEv2Payload], raw: [UInt8]) throws {
        guard case .initSent(let state) = phase else { return }
        if let cookieNotify = payloads.notifies(IKEv2NotifyType.cookie).first {
            // 服务器要求先回带 cookie 的 IKE_SA_INIT（防 DoS），同一个 SPI 重来一遍。
            guard cookie == nil else { throw IPSecError.malformed("重复的 COOKIE") }
            cookie = cookieNotify.data
            sendInit()
            return
        }
        if let invalidKE = payloads.notifies(IKEv2NotifyType.invalidKEPayload).first {
            var reader = ByteReader(invalidKE.data)
            guard let wanted = DHGroup(rawValue: try reader.u16()), wanted != dhGroup else {
                throw IPSecError.noProposalChosen
            }
            logger.debug("服务器要 DH 组 \(wanted.rawValue)，重发 IKE_SA_INIT")
            dhGroup = wanted
            spiI = UInt64.random(in: 1 ... .max)
            sendInit()
            return
        }
        if let error = payloads.firstErrorNotify {
            throw error.type == IKEv2NotifyType.noProposalChosen ? IPSecError.noProposalChosen : IPSecError.notify(error.type)
        }
        let suite = try IKEv2Proposals.selectedIKE(payloads.sa)
        guard let ke = payloads.ke, ke.group == state.keyPair.group.rawValue, let nonceR = payloads.nonce,
              (16...256).contains(nonceR.count), header.responderSPI != 0 else {
            throw IPSecError.malformed("IKE_SA_INIT 回复缺载荷")
        }
        let shared = try state.keyPair.sharedSecret(peerPublicValue: ke.data)
        spiR = header.responderSPI
        keys = IKESAKeys.derive(suite: suite, sharedSecret: shared, nonceI: state.nonce, nonceR: nonceR,
                                spiI: spiI, spiR: spiR)
        // 从这里起走 4500。
        natt = true
        try sendAuth(AuthState(nonceI: state.nonce, nonceR: nonceR, initRequest: state.request,
                               initResponse: raw, childSPI: UInt32.random(in: 0x100 ... .max)))
    }

    private var usesEAP: Bool { if case .eapMSCHAPv2 = configuration.authentication { true } else { false } }

    /// 服务器用预共享密钥证明自己（PSK，或 EAP 时网关的那把 PSK）。这时不发 CERTREQ。
    private var serverUsesSharedKey: Bool {
        switch configuration.authentication {
        case .presharedKey: true
        case .eapMSCHAPv2(_, _, let serverSecret): serverSecret != nil
        case .certificate: false
        }
    }

    private func sendAuth(_ state: AuthState) throws {
        guard let keys else { return }
        let idi = configuration.localID
        var payloads: [IKEv2Payload] = [.idi(idi)]
        switch configuration.authentication {
        case .presharedKey:
            break
        case .certificate(let identity):
            payloads += identity.certificates.map { .cert(encoding: 4, data: Array(SecCertificateCopyData($0) as Data)) }
        case .eapMSCHAPv2:
            break
        }
        if !serverUsesSharedKey {
            // 不发 CERTREQ 的话 strongSwan 默认（send_cert = ifasked）不发证书。
            payloads.append(.certreq(encoding: 4,
                                     data: IKEv2Certificates.certificateRequestHashes(anchors: configuration.serverTrust.anchors)))
        }
        if let remoteID = configuration.remoteID { payloads.append(.idr(remoteID)) }
        // EAP 时第一轮不带 AUTH（RFC 7296 §2.16）。
        if !usesEAP { payloads.append(try authPayload(signedOctets: state.ourOctets(keys, id: idi))) }
        payloads += [
            .cp(IKEv2Configuration(type: IKEv2Configuration.request, attributes: [
                .init(type: IKEv2Configuration.Attribute.internalIP4Address, value: []),
                .init(type: IKEv2Configuration.Attribute.internalIP4Netmask, value: []),
                .init(type: IKEv2Configuration.Attribute.internalIP4DNS, value: []),
                .init(type: IKEv2Configuration.Attribute.internalIP4Subnet, value: []),
            ])),
            .sa(IKEv2Proposals.esp(spi: state.childSPI)),
            .tsi([.any]),
            .tsr([.any]),
            .notify(IKEv2Notify(type: IKEv2NotifyType.espTFCPaddingNotSupported)),
            .notify(IKEv2Notify(type: IKEv2NotifyType.nonFirstFragmentsAlso)),
        ]
        phase = .authSent(state)
        try request(.ikeAuth, payloads: payloads) { [self] _, payloads, _ in
            try handleAuthResponse(payloads: payloads, state: state)
        }
    }

    private func authPayload(signedOctets: [UInt8]) throws -> IKEv2Payload {
        guard let keys else { throw IPSecError.malformed("还没有密钥") }
        switch configuration.authentication {
        case .presharedKey(let secret):
            return .auth(method: 2, data: sharedKeyAuth(secret: secret, octets: signedOctets, keys: keys))
        case .certificate(let identity):
            let (method, data) = try IKEv2Certificates.sign(signedOctets, with: identity.privateKey)
            return .auth(method: method, data: data)
        case .eapMSCHAPv2:
            throw IPSecError.malformed("EAP 的 AUTH 要等 MSK")
        }
    }

    private func sharedKeyAuth(secret: [UInt8], octets: [UInt8], keys: IKESAKeys) -> [UInt8] {
        let padKey = keys.suite.prf(key: secret, data: Array("Key Pad for IKEv2".utf8))
        return keys.suite.prf(key: padKey, data: octets)
    }

    private func throwIfError(_ payloads: [IKEv2Payload]) throws {
        guard let error = payloads.firstErrorNotify else { return }
        switch error.type {
        case IKEv2NotifyType.authenticationFailed: throw usesEAP ? IPSecError.eapFailed : IPSecError.authenticationFailed
        case IKEv2NotifyType.noProposalChosen: throw IPSecError.noProposalChosen
        case IKEv2NotifyType.tsUnacceptable: throw IPSecError.trafficSelectorsUnacceptable
        case IKEv2NotifyType.internalAddressFailure, IKEv2NotifyType.failedCPRequired:
            throw IPSecError.noVirtualAddress
        default: throw IPSecError.notify(error.type)
        }
    }

    /// IKE_AUTH 的回复：先核服务器的身份与 AUTH；EAP 就接着走 EAP，否则建好。
    private func handleAuthResponse(payloads: [IKEv2Payload], state: AuthState) throws {
        guard let keys else { return }
        if usesEAP, payloads.firstErrorNotify == nil, let eap = payloads.eap, state.serverAuthenticated {
            try handleEAP(eap, state: state)
            return
        }
        try throwIfError(payloads)
        guard let idr = payloads.idr ?? state.peerID, let auth = payloads.auth else {
            throw IPSecError.malformed("IKE_AUTH 回复缺 IDr / AUTH")
        }
        if let expected = configuration.remoteID, expected != idr {
            throw IPSecError.peerIdentityMismatch(expected: describe(expected), actual: describe(idr))
        }
        let octets = state.peerOctets(keys, id: idr)
        if auth.method == 2 {
            // 共享密钥：PSK，或 EAP 结束后的 MSK。
            let secret: [UInt8]
            switch configuration.authentication {
            case .presharedKey(let psk): secret = psk
            case .eapMSCHAPv2 where state.serverAuthenticated:
                guard let msk = state.eap.msk else { throw IPSecError.peerAuthenticationFailed }
                secret = msk
            case .eapMSCHAPv2(_, _, let serverSecret?):
                // 拨号网关的第一轮回复：网关用 PSK 证明自己，接着走 EAP（RFC 7296 §2.16）。
                secret = serverSecret
            default: throw IPSecError.unsupportedAuthenticationMethod(2)
            }
            guard constantTimeEqual(sharedKeyAuth(secret: secret, octets: octets, keys: keys), auth.data) else {
                throw IPSecError.peerAuthenticationFailed
            }
            if usesEAP, !state.serverAuthenticated {
                var next = state
                next.serverAuthenticated = true
                next.peerID = idr
                phase = .authSent(next)
                guard let eap = payloads.eap else { throw IPSecError.malformed("EAP 回复缺 EAP 载荷") }
                try handleEAP(eap, state: next)
                return
            }
            try finishAuth(payloads: payloads, state: state)
            return
        }
        // 证书签名：先核签名，再（在别的线程上）评估证书链，可能还要问用户。
        let chain = payloads.certificates.filter { $0.encoding == 4 }
            .compactMap { SecCertificateCreateWithData(nil, Data($0.data) as CFData) }
        guard let leaf = chain.first else { throw IPSecError.missingServerCertificate }
        try IKEv2Certificates.verify(method: auth.method, data: auth.data, octets: octets, certificate: leaf)
        let expected = configuration.remoteID
            ?? configuration.serverName.map(IKEv2Identification.init(text:))
        checkServerCertificate(chain: chain, expected: expected) { [self] in
            if usesEAP {
                var next = state
                next.serverAuthenticated = true
                next.peerID = idr
                phase = .authSent(next)
                guard let eap = payloads.eap else { throw IPSecError.malformed("EAP 回复缺 EAP 载荷") }
                try handleEAP(eap, state: next)
            } else {
                try finishAuth(payloads: payloads, state: state)
            }
        }
    }

    private func checkServerCertificate(chain: [SecCertificate], expected: IKEv2Identification?,
                                        then continuation: @escaping () throws -> Void) {
        let trust = configuration.serverTrust
        let fingerprint = Array(SHA256.hash(data: SecCertificateCopyData(chain[0]) as Data))
        if trust.pinnedFingerprints.contains(fingerprint) {
            runOnLoop(continuation)
            return
        }
        let boxed = UncheckedBox((chain, continuation))
        Task.detached { [weak self] in
            let problem = IKEv2Certificates.evaluate(chain: boxed.value.0, anchors: trust.anchors, expected: expected)
            var decision = problem == nil
            if let problem, let approve = trust.approve { decision = await approve(problem) }
            let accepted = decision
            guard let self else { return }
            eventLoop.execute { [self] in
                guard case .authSent = phase else { return }
                if accepted {
                    runOnLoop(boxed.value.1)
                } else {
                    terminate(.serverCertificateRejected(problem!))
                }
            }
        }
    }

    private func runOnLoop(_ body: () throws -> Void) {
        do {
            try body()
        } catch let error as IPSecError {
            terminate(error)
        } catch {
            terminate(.malformed(String(describing: error)))
        }
    }

    // MARK: - EAP-MSCHAPv2

    private func handleEAP(_ packet: [UInt8], state: AuthState) throws {
        guard case .eapMSCHAPv2(let username, let password, _) = configuration.authentication else { return }
        var state = state
        let message = try EAPMessage(packet)
        switch message.code {
        case EAPMessage.success:
            guard state.eap.authenticatorVerified, let msk = state.eap.mskCandidate, let keys else {
                throw IPSecError.peerAuthenticationFailed
            }
            state.eap.msk = msk
            phase = .authSent(state)
            let auth = sharedKeyAuth(secret: msk, octets: state.ourOctets(keys, id: configuration.localID), keys: keys)
            try request(.ikeAuth, payloads: [.auth(method: 2, data: auth)]) { [self] _, payloads, _ in
                try handleAuthResponse(payloads: payloads, state: state)
            }
            return
        case EAPMessage.failure:
            throw IPSecError.eapFailed
        case EAPMessage.request:
            break
        default:
            throw IPSecError.malformed("EAP 码 \(message.code)")
        }
        let reply: [UInt8]
        switch message.type {
        case EAPMessage.identity:
            reply = EAPMessage.response(id: message.id, type: EAPMessage.identity, data: Array(username.utf8))
        case EAPMessage.mschapv2:
            let (response, update) = try MSCHAPv2Exchange.respond(to: message, username: username, password: password,
                                                                  state: state.eap)
            state.eap = update
            reply = response
        case EAPMessage.notification:
            reply = EAPMessage.response(id: message.id, type: EAPMessage.notification, data: [])
        default:
            // 服务器先提了别的方法：回 Nak 要 MSCHAPv2（RFC 3748 §5.3.1）。
            guard !state.eap.nakSent else { throw IPSecError.unsupportedEAPMethod(message.type) }
            state.eap.nakSent = true
            reply = EAPMessage.response(id: message.id, type: EAPMessage.nak, data: [EAPMessage.mschapv2])
        }
        phase = .authSent(state)
        try request(.ikeAuth, payloads: [.eap(reply)]) { [self] _, payloads, _ in
            try handleAuthResponse(payloads: payloads, state: state)
        }
    }

    /// 服务器已证明自己：取虚拟地址、DNS、CHILD SA，建好。
    private func finishAuth(payloads: [IKEv2Payload], state: AuthState) throws {
        try throwIfError(payloads)
        guard let address = payloads.cp?.values(IKEv2Configuration.Attribute.internalIP4Address)
            .first(where: { $0.count == 4 }) else {
            throw IPSecError.noVirtualAddress
        }
        let dns = payloads.cp?.values(IKEv2Configuration.Attribute.internalIP4DNS)
            .filter { $0.count == 4 }.map { IPv4Address(bytes: $0) } ?? []
        let (suite, peerSPI) = try IKEv2Proposals.selectedESP(payloads.sa)
        let child = makeChildSA(suite: suite, sharedSecret: nil, nonceI: state.nonceI, nonceR: state.nonceR,
                                ourSPI: state.childSPI, peerSPI: peerSPI, weInitiated: true)
        phase = .established
        startDeadPeerDetection()
        events(.established(IPSecTunnelParameters(virtualAddress: IPv4Address(bytes: address), dnsServers: dns,
                                                  remoteSelectors: payloads.tsr ?? [.any])))
        events(.childSAInstalled(child))
    }

    /// 由协商结果建 ESP SA。`weInitiated`：这次交换是不是我们发起的（决定哪段密钥是入、哪段是出）。
    private func makeChildSA(suite: ESPSuite, sharedSecret: [UInt8]?, nonceI: [UInt8], nonceR: [UInt8],
                             ourSPI: UInt32, peerSPI: UInt32, weInitiated: Bool) -> ESPSecurityAssociation {
        let keys = self.keys!
        let material = ChildSAKeys.derive(prf: keys.suite.prf, skD: keys.skD, suite: suite, sharedSecret: sharedSecret,
                                          nonceI: nonceI, nonceR: nonceR)
        let fromUs = weInitiated ? material.initiatorToResponder : material.responderToInitiator
        let toUs = weInitiated ? material.responderToInitiator : material.initiatorToResponder
        childSAs[ourSPI] = ChildSARecord(outboundSPI: peerSPI)
        return ESPSecurityAssociation(
            encryption: suite.encryption, integrity: suite.integrity,
            outbound: .init(spi: peerSPI, encryptionKey: fromUs.enc, integrityKey: fromUs.integ),
            inbound: .init(spi: ourSPI, encryptionKey: toUs.enc, integrityKey: toUs.integ))
    }

    // MARK: - 收包

    /// 收到一个 IKE 报文（已去掉 non-ESP marker）。
    func receive(_ bytes: [UInt8]) {
        eventLoop.preconditionInEventLoop()
        guard !isTerminated else { return }
        let header: IKEv2Header
        let outer: [IKEv2Payload]
        do {
            (header, outer) = try IKEv2Message.decode(bytes)
        } catch {
            logger.debug("丢弃解析不了的 IKE 报文：\(error)")
            return
        }
        if header.exchange == .ikeSAInit {
            guard header.initiatorSPI == spiI else { return }
        } else if header.initiatorSPI != spiI || header.responderSPI != spiR {
            if let retired, header.initiatorSPI == retired.spiI, header.responderSPI == retired.spiR, !header.isResponse {
                answerOnRetiredSA(header: header, bytes: bytes)
            }
            return
        }
        lastHeardFromPeer = .now()
        let payloads: [IKEv2Payload]
        if header.exchange == .ikeSAInit {
            payloads = outer
        } else {
            guard let keys else { return }
            do {
                guard let inner = try IKEv2Message.decrypt(bytes, keys: inboundKeys(keys)) else { return }
                payloads = inner
            } catch {
                // 完整性不对的报文一律丢掉，不回应（RFC 7296 §2.21.1）。
                logger.debug("丢弃解不开的 IKE 报文：\(error)")
                return
            }
        }
        if header.isResponse {
            guard let pending, pending.messageID == header.messageID else { return }
            pending.timer?.cancel()
            self.pending = nil
            do {
                try pending.handler(header, payloads, bytes)
            } catch let error as IPSecError {
                terminate(error)
            } catch {
                terminate(.malformed(String(describing: error)))
            }
        } else {
            handlePeerRequest(header: header, payloads: payloads)
        }
    }

    private var isTerminated: Bool { if case .terminated = phase { true } else { false } }

    private func inboundKeys(_ keys: IKESAKeys) -> IKEv2SKKeys { originalInitiator ? keys.inbound : keys.outbound }
    private func outboundKeys(_ keys: IKESAKeys) -> IKEv2SKKeys { originalInitiator ? keys.outbound : keys.inbound }

    // MARK: - 对端的请求

    private func handlePeerRequest(header: IKEv2Header, payloads: [IKEv2Payload]) {
        if let last = lastResponse, header.messageID == last.id {
            // 对端没收到我们的回应、重发了请求：原样再回一次。
            send(last.bytes, natt)
            return
        }
        guard header.messageID == expectedPeerRequestID else { return }
        expectedPeerRequestID &+= 1
        var reply: [IKEv2Payload] = []
        var afterReply: (() -> Void)?
        switch header.exchange {
        case .informational:
            for payload in payloads {
                guard case .delete(let protocolID, let spis) = payload else { continue }
                if protocolID == IKEv2Proposal.protocolIKE {
                    // 服务器关掉了整个 IKE SA：回个空的确认，然后结束。
                    afterReply = { [self] in terminate(.deletedByPeer) }
                } else if protocolID == IKEv2Proposal.protocolESP {
                    var ours: [[UInt8]] = []
                    for spi in spis where spi.count == 4 {
                        var reader = ByteReader(spi)
                        guard let outboundSPI = try? reader.u32(),
                              let entry = childSAs.first(where: { $0.value.outboundSPI == outboundSPI }) else { continue }
                        childSAs[entry.key] = nil
                        var bytes: [UInt8] = []
                        bytes.appendU32(entry.key)
                        ours.append(bytes)
                        let inbound = entry.key
                        events(.childSARemoved(inboundSPI: inbound))
                    }
                    if !ours.isEmpty { reply.append(.delete(protocolID: IKEv2Proposal.protocolESP, spis: ours)) }
                }
            }
        case .createChildSA:
            do {
                (reply, afterReply) = try handleCreateChildSA(payloads)
            } catch {
                reply = [.notify(IKEv2Notify(type: IKEv2NotifyType.noAdditionalSAs))]
            }
        default:
            reply = [.notify(IKEv2Notify(type: IKEv2NotifyType.invalidSyntax))]
        }
        respond(to: header, payloads: reply)
        afterReply?()
    }

    /// 旧 IKE SA 上来的请求（重协商之后服务器用它发 DELETE）：回一个空的确认；是删 IKE SA 的就把旧 SA 丢掉。
    private func answerOnRetiredSA(header: IKEv2Header, bytes: [UInt8]) {
        guard var retired else { return }
        let inbound = retired.originalInitiator ? retired.keys.inbound : retired.keys.outbound
        let outbound = retired.originalInitiator ? retired.keys.outbound : retired.keys.inbound
        if let last = retired.lastResponse, last.id == header.messageID {
            send(last.bytes, natt)
            return
        }
        guard let payloads = try? IKEv2Message.decrypt(bytes, keys: inbound) else { return }
        let reply = IKEv2Header(initiatorSPI: retired.spiI, responderSPI: retired.spiR, exchange: header.exchange,
                                flags: IKEv2Header.flagResponse | (retired.originalInitiator ? IKEv2Header.flagInitiator : 0),
                                messageID: header.messageID)
        guard let response = try? IKEv2Message.encodeEncrypted(header: reply, payloads: [], keys: outbound) else { return }
        send(response, natt)
        let deletesIKE = payloads.contains {
            if case .delete(let protocolID, _) = $0 { return protocolID == IKEv2Proposal.protocolIKE }
            return false
        }
        if deletesIKE {
            self.retired = nil
        } else {
            retired.lastResponse = (header.messageID, response)
            self.retired = retired
        }
    }

    /// 服务器发起的 CREATE_CHILD_SA：重协商 CHILD SA，或重协商 IKE SA。
    private func handleCreateChildSA(_ payloads: [IKEv2Payload]) throws -> ([IKEv2Payload], (() -> Void)?) {
        guard let keys, let proposals = payloads.sa, let nonceI = payloads.nonce else {
            throw IPSecError.malformed("CREATE_CHILD_SA 缺载荷")
        }
        let nonceR = randomBytes(32)
        if proposals.first?.protocolID == IKEv2Proposal.protocolIKE {
            // 重协商 IKE SA：选一个我们支持的提议，用它的 DH 组回 KE。
            let (proposal, suite) = try chooseIKEProposal(proposals)
            guard let ke = payloads.ke, ke.group == suite.dh.rawValue, proposal.spi.count == 8 else {
                throw IPSecError.malformed("IKE 重协商缺 KE")
            }
            let keyPair = suite.dh.makeKeyPair()
            let shared = try keyPair.sharedSecret(peerPublicValue: ke.data)
            var spiReader = ByteReader(proposal.spi)
            let newSpiI = try spiReader.u64()
            let newSpiR = UInt64.random(in: 1 ... .max)
            var ourSPI: [UInt8] = []
            ourSPI.appendU64(newSpiR)
            let reply: [IKEv2Payload] = [
                .sa([IKEv2Proposal(number: proposal.number, protocolID: IKEv2Proposal.protocolIKE, spi: ourSPI,
                                   transforms: transforms(for: suite))]),
                .nonce(nonceR),
                .ke(group: suite.dh.rawValue, data: keyPair.publicValue),
            ]
            let newKeys = IKESAKeys.rekey(oldSKd: keys.skD, oldPRF: keys.suite.prf, suite: suite, sharedSecret: shared,
                                          nonceI: nonceI, nonceR: nonceR, spiI: newSpiI, spiR: newSpiR)
            // 回应用旧 IKE SA 发出去之后再切到新的：新 SA 的原始发起方是服务器。
            return (reply, { [self] in
                retired = RetiredSA(spiI: spiI, spiR: spiR, originalInitiator: originalInitiator, keys: keys,
                                    lastResponse: lastResponse)
                self.keys = newKeys
                spiI = newSpiI
                spiR = newSpiR
                originalInitiator = false
                nextRequestID = 0
                expectedPeerRequestID = 0
                lastResponse = nil
                pending?.timer?.cancel()
                pending = nil
                logger.debug("IKE SA 已按服务器的要求重协商")
            })
        }
        // 重协商 CHILD SA。
        let (proposal, suite) = try chooseESPProposal(proposals)
        var shared: [UInt8]?
        var reply: [IKEv2Payload] = []
        let ourSPI = UInt32.random(in: 0x100 ... .max)
        var ourSPIBytes: [UInt8] = []
        ourSPIBytes.appendU32(ourSPI)
        reply.append(.sa([IKEv2Proposal(number: proposal.number, protocolID: IKEv2Proposal.protocolESP,
                                        spi: ourSPIBytes, transforms: espTransforms(for: suite))]))
        reply.append(.nonce(nonceR))
        if let group = suite.dh {
            guard let ke = payloads.ke, ke.group == group.rawValue else { throw IPSecError.malformed("缺 KE") }
            let keyPair = group.makeKeyPair()
            shared = try keyPair.sharedSecret(peerPublicValue: ke.data)
            reply.append(.ke(group: group.rawValue, data: keyPair.publicValue))
        }
        reply.append(.tsi(payloads.tsi ?? [.any]))
        reply.append(.tsr(payloads.tsr ?? [.any]))
        var spiReader = ByteReader(proposal.spi)
        let peerSPI = try spiReader.u32()
        // 这次交换的发起方是服务器：KEYMAT 的「i」是它，nonce 的顺序也是它的在前。
        let child = makeChildSA(suite: suite, sharedSecret: shared, nonceI: nonceI, nonceR: nonceR,
                                ourSPI: ourSPI, peerSPI: peerSPI, weInitiated: false)
        return (reply, { [self] in events(.childSAInstalled(child)) })
    }

    private func chooseIKEProposal(_ proposals: [IKEv2Proposal]) throws -> (IKEv2Proposal, IKESuite) {
        for proposal in proposals where proposal.protocolID == IKEv2Proposal.protocolIKE {
            let pick = { (kind: IKEv2Transform.Kind) in proposal.transforms.filter { $0.kind == kind } }
            for e in pick(.encryption) {
                guard let encryption = EncryptionAlgorithm(transformID: e.id, keyBits: e.keyLength.map(Int.init)),
                      encryption != .tripleDES else { continue }
                guard let prf = pick(.prf).lazy.compactMap({ PRFAlgorithm(rawValue: $0.id) }).first,
                      let dh = pick(.dh).lazy.compactMap({ DHGroup(rawValue: $0.id) }).first else { continue }
                let integrity = encryption.isAEAD ? nil
                    : pick(.integrity).lazy.compactMap({ IntegrityAlgorithm(rawValue: $0.id) }).first
                if !encryption.isAEAD, integrity == nil { continue }
                return (proposal, IKESuite(encryption: encryption, prf: prf, integrity: integrity, dh: dh))
            }
        }
        throw IPSecError.noProposalChosen
    }

    private func chooseESPProposal(_ proposals: [IKEv2Proposal]) throws -> (IKEv2Proposal, ESPSuite) {
        for proposal in proposals where proposal.protocolID == IKEv2Proposal.protocolESP && proposal.spi.count == 4 {
            let pick = { (kind: IKEv2Transform.Kind) in proposal.transforms.filter { $0.kind == kind } }
            if !pick(.esn).isEmpty, !pick(.esn).contains(where: { $0.id == 0 }) { continue }
            for e in pick(.encryption) {
                guard let encryption = EncryptionAlgorithm(transformID: e.id, keyBits: e.keyLength.map(Int.init)),
                      encryption != .tripleDES else { continue }
                let integrity = encryption.isAEAD ? nil
                    : pick(.integrity).lazy.compactMap({ IntegrityAlgorithm(rawValue: $0.id) }).first
                if !encryption.isAEAD, integrity == nil { continue }
                let dhTransforms = pick(.dh).filter { $0.id != 0 }
                let dh = dhTransforms.lazy.compactMap { DHGroup(rawValue: $0.id) }.first
                if !dhTransforms.isEmpty, dh == nil { continue }
                return (proposal, ESPSuite(encryption: encryption, integrity: integrity, dh: dh))
            }
        }
        throw IPSecError.noProposalChosen
    }

    private func transforms(for suite: IKESuite) -> [IKEv2Transform] {
        var list = [IKEv2Transform(.encryption, suite.encryption.transformID, keyLength: suite.encryption.keyBits.map(UInt16.init)),
                    IKEv2Transform(.prf, suite.prf.rawValue)]
        if let integrity = suite.integrity { list.append(IKEv2Transform(.integrity, integrity.rawValue)) }
        list.append(IKEv2Transform(.dh, suite.dh.rawValue))
        return list
    }

    private func espTransforms(for suite: ESPSuite) -> [IKEv2Transform] {
        var list = [IKEv2Transform(.encryption, suite.encryption.transformID, keyLength: suite.encryption.keyBits.map(UInt16.init))]
        if let integrity = suite.integrity { list.append(IKEv2Transform(.integrity, integrity.rawValue)) }
        if let dh = suite.dh { list.append(IKEv2Transform(.dh, dh.rawValue)) }
        list.append(IKEv2Transform(.esn, 0))
        return list
    }

    private func respond(to header: IKEv2Header, payloads: [IKEv2Payload]) {
        guard let keys else { return }
        let reply = IKEv2Header(initiatorSPI: spiIForHeader, responderSPI: spiRForHeader, exchange: header.exchange,
                                flags: IKEv2Header.flagResponse | (originalInitiator ? IKEv2Header.flagInitiator : 0),
                                messageID: header.messageID)
        guard let bytes = try? IKEv2Message.encodeEncrypted(header: reply, payloads: payloads, keys: outboundKeys(keys)) else {
            return
        }
        lastResponse = (header.messageID, bytes)
        send(bytes, natt)
    }

    // 头里的 SPI 永远是「原始发起方 | 原始响应方」。
    private var spiIForHeader: UInt64 { spiI }
    private var spiRForHeader: UInt64 { spiR }

    // MARK: - 我们的请求

    private func request(_ exchange: IKEv2ExchangeType, payloads: [IKEv2Payload],
                         handler: @escaping (IKEv2Header, [IKEv2Payload], [UInt8]) throws -> Void) throws {
        guard let keys else { return }
        let messageID = nextRequestID
        nextRequestID &+= 1
        let header = IKEv2Header(initiatorSPI: spiIForHeader, responderSPI: spiRForHeader, exchange: exchange,
                                 flags: originalInitiator ? IKEv2Header.flagInitiator : 0, messageID: messageID)
        let bytes = try IKEv2Message.encodeEncrypted(header: header, payloads: payloads, keys: outboundKeys(keys))
        transmit(messageID: messageID, bytes: bytes, handler: handler)
    }

    private func transmit(messageID: UInt32, bytes: [UInt8],
                          handler: @escaping (IKEv2Header, [IKEv2Payload], [UInt8]) throws -> Void) {
        pending?.timer?.cancel()
        pending = PendingRequest(messageID: messageID, bytes: bytes, attempt: 0, timer: nil, handler: handler)
        sendPending()
    }

    private func sendPending() {
        guard var pending else { return }
        send(pending.bytes, natt)
        let delay = configuration.initialRetransmit * (1 << Int64(min(pending.attempt, 10)))
        pending.timer = eventLoop.scheduleTask(in: delay) { [weak self] in self?.retransmit() }
        self.pending = pending
    }

    private func retransmit() {
        guard var pending else { return }
        pending.attempt += 1
        guard pending.attempt <= configuration.retransmitCount else {
            self.pending = nil
            terminate(phaseIsEstablished ? .deadPeer : .noResponse)
            return
        }
        self.pending = pending
        sendPending()
    }

    private var phaseIsEstablished: Bool { if case .established = phase { true } else { false } }

    // MARK: - 存活检测、关闭

    private func startDeadPeerDetection() {
        let interval = configuration.deadPeerInterval
        dpdTask = eventLoop.scheduleRepeatedTask(initialDelay: interval, delay: interval) { [weak self] _ in
            self?.deadPeerTick()
        }
    }

    /// 隧道收到 ESP 包时告诉会话「对端还活着」。
    func noteInboundTraffic() { lastHeardFromPeer = .now() }

    private func deadPeerTick() {
        guard phaseIsEstablished, pending == nil, NIODeadline.now() - lastHeardFromPeer >= configuration.deadPeerInterval else {
            return
        }
        try? request(.informational, payloads: []) { _, _, _ in }
    }

    /// 本端关闭：发 DELETE（不等回应），然后结束。
    func close() {
        eventLoop.preconditionInEventLoop()
        guard !isTerminated else { return }
        if phaseIsEstablished, let keys {
            let header = IKEv2Header(initiatorSPI: spiIForHeader, responderSPI: spiRForHeader, exchange: .informational,
                                     flags: originalInitiator ? IKEv2Header.flagInitiator : 0, messageID: nextRequestID)
            if let bytes = try? IKEv2Message.encodeEncrypted(header: header,
                                                             payloads: [.delete(protocolID: IKEv2Proposal.protocolIKE, spis: [])],
                                                             keys: outboundKeys(keys)) {
                send(bytes, natt)
            }
        }
        terminate(nil)
    }

    private func terminate(_ error: IPSecError?) {
        guard !isTerminated else { return }
        phase = .terminated
        pending?.timer?.cancel()
        pending = nil
        dpdTask?.cancel()
        dpdTask = nil
        if let error { logger.info("IKE SA 结束：\(error)") }
        events(.terminated(error))
    }

    /// 当前是否走 NAT-T（4500）。
    var usesNATTraversal: Bool { natt }

    // MARK: - 工具

    /// NAT_DETECTION_*_IP = SHA1(SPIi | SPIr | IP | 端口)。
    private func natHash(spiI: UInt64, spiR: UInt64, address: SocketAddress) -> [UInt8] {
        var data: [UInt8] = []
        data.appendU64(spiI)
        data.appendU64(spiR)
        switch address {
        case .v4(let v4):
            withUnsafeBytes(of: v4.address.sin_addr) { data += $0 }
        case .v6(let v6):
            withUnsafeBytes(of: v6.address.sin6_addr) { data += $0 }
        default:
            break
        }
        data.appendU16(UInt16(address.port ?? 500))
        return Array(Insecure.SHA1.hash(data: data))
    }

    private func describe(_ id: IKEv2Identification) -> String { id.displayText }
}

/// 把非 Sendable 的值交给另一个任务（调用方保证只在一处用）。
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
