import Crypto
import Logging
import NIOCore

/// Cisco IPSec（IKEv1）的协商参数：预共享密钥（组密码）+ 可选的 XAuth 用户名密码。
public struct IKEv1SessionConfiguration: Sendable {
    public enum Mode: Sendable { case aggressive, main }

    public struct XAuth: Sendable {
        public var username: String
        public var password: String
        public init(username: String, password: String) {
            self.username = username
            self.password = password
        }
    }

    public var server: SocketAddress
    public var natTraversalPort: Int = 4500
    /// Cisco 的「组名」用 Aggressive Mode（组名当身份，明文发出去）；Main Mode 时服务器按来源地址找密钥。
    public var mode: Mode = .aggressive
    /// 第一阶段的身份。组名用 `keyID`（Cisco 的习惯）。
    public var localID: IKEv2Identification
    /// 预共享密钥（Cisco 叫「组密码」）。
    public var presharedKey: [UInt8]
    public var xauth: XAuth?
    /// Aggressive Mode 第一条就要带 KE，只能押一个组；服务器不接受就按顺序换下一个。
    public var dhGroups: [DHGroup] = [.modp2048, .modp1024]
    public var initialRetransmit: TimeAmount = .milliseconds(1000)
    public var retransmitCount: Int = 5
    public var deadPeerInterval: TimeAmount = .seconds(30)
    /// 我们提的 ESP SA 寿命；到 85% 自己重协商。
    public var childLifetime: TimeAmount = .hours(1)

    public init(server: SocketAddress, localID: IKEv2Identification, presharedKey: [UInt8], xauth: XAuth? = nil) {
        self.server = server
        self.localID = localID
        self.presharedKey = presharedKey
        self.xauth = xauth
    }
}

/// IKEv1 发起方（RFC 2409、RFC 3947 NAT-T、draft-beaulieu XAuth、draft-dukes Mode Config、RFC 3706 DPD）。
/// 全部在 `eventLoop`（lwIP 线程）上跑。
final class IKEv1Session: IPSecKeyExchange, @unchecked Sendable {  // 只在 eventLoop 上用
    private let configuration: IKEv1SessionConfiguration
    private let eventLoop: any EventLoop
    private let send: ([UInt8], _ natt: Bool) -> Void
    private let events: (IPSecKeyExchangeEvent) -> Void
    private let logger: Logger

    private var cookieI = UInt64.random(in: 1 ... .max)
    private var cookieR: UInt64 = 0
    private var natt = false
    private var keys: IKEv1Phase1Keys?
    /// 第一阶段最后一个 CBC 密文块：之后每个新交换的 IV 都从它派生。
    private var phase1IV: [UInt8] = []
    /// 进行中的交换（按 Message ID）的 IV 链。
    private var exchangeIVs: [UInt32: [UInt8]] = [:]
    private var phase: Phase = .idle
    private var pending: Pending?
    /// 我们回过的报文（对端重发同一条时原样再回）：Message ID → 字节。
    private var answered: [UInt32: [UInt8]] = [:]
    /// 每个 M-ID 最后收到的那条（认重发用）。
    private var lastReceived: [UInt32: [UInt8]] = [:]
    private var groupIndex = 0
    private var peerSupportsDPD = false
    private var lastHeardFromPeer = NIODeadline.now()
    private var dpdTask: RepeatedTask?
    private var dpd: (sequence: UInt32, attempt: Int, deadline: NIODeadline)?
    private var dpdSequence = UInt32.random(in: 1...0x7FFF_FFFF)
    private var parameters: IPSecTunnelParameters?
    /// 入方向 SPI → 出方向 SPI。
    private var childSAs: [UInt32: UInt32] = [:]
    private var rekeyTimer: Scheduled<Void>?
    /// 服务器发起的 Quick Mode，等它的第三条。
    private var peerQuickModes: [UInt32: PeerQuickMode] = [:]

    private enum Phase {
        case idle
        case phase1(Phase1State)
        /// 第一阶段完成，等服务器发 XAuth 的请求。
        case xauth
        case modeConfig
        case quickMode
        case established
        case terminated
    }

    private struct Phase1State {
        var keyPair: any DHKeyPair
        var nonce: [UInt8]
        /// SAi_b：我们发的 SA 载荷正文。
        var saBody: [UInt8]
        var idBody: [UInt8]
        var mainModeStep = 0
        /// Main Mode 第二条选回来的变换。
        var chosen: IKEv1SA.Transform?
        var lastSentFinal: [UInt8]?
    }

    private struct Pending {
        var messageID: UInt32
        var exchange: UInt8
        var bytes: [UInt8]
        var attempt: Int
        var timer: Scheduled<Void>?
        var handler: (IKEv1Message.Decoded, [UInt8]) throws -> Void
    }

    private struct PeerQuickMode {
        var nonceI: [UInt8]
        var nonceR: [UInt8]
        var suite: ESPSuite
        var peerSPI: UInt32
        var ourSPI: UInt32
        var sharedSecret: [UInt8]?
    }

    init(configuration: IKEv1SessionConfiguration, eventLoop: any EventLoop, logger: Logger,
         send: @escaping ([UInt8], _ natt: Bool) -> Void, events: @escaping (IPSecKeyExchangeEvent) -> Void) {
        self.configuration = configuration
        self.eventLoop = eventLoop
        self.logger = logger
        self.send = send
        self.events = events
    }

    // MARK: - 第一阶段

    private static let vendorIDs: [[UInt8]] = [
        hex("4a131c81070358455c5728f20e95452f"), // RFC 3947 NAT-T
        hex("09002689dfd6b712"),                 // XAuth
        hex("afcad71368a1f1c96b8696fc77570100"), // RFC 3706 DPD
        hex("12f5f28c457168a9702d9fe274cc0100"), // Cisco Unity（Cisco 网关据此给 Mode Config）
    ]
    private static let dpdVendorID = hex("afcad71368a1f1c96b8696fc77570100")

    func start() {
        eventLoop.preconditionInEventLoop()
        sendFirst()
    }

    private func phase1Transforms(groups: [DHGroup]) -> [IKEv1SA.Transform] {
        let auth: UInt16 = configuration.xauth == nil ? 1 : 65001 // XAUTHInitPreShared
        var transforms: [IKEv1SA.Transform] = []
        let suites: [(UInt16, UInt16?, IKEv1Hash)] = [
            (7, 256, .sha256), (7, 128, .sha256), (7, 256, .sha1), (7, 128, .sha1), (5, nil, .sha1),
        ]
        for group in groups {
            for (encryption, bits, hash) in suites {
                var attributes: [IKEv1Attribute] = [.short(1, encryption)]
                if let bits { attributes.append(.short(14, bits)) }
                attributes += [.short(2, hash.rawValue), .short(3, auth), .short(4, group.rawValue),
                               .short(11, 1), .long(12, [0, 1, 0x51, 0x80])] // 86400 秒
                transforms.append(IKEv1SA.Transform(number: UInt8(transforms.count + 1), id: 1, attributes: attributes))
            }
        }
        return transforms
    }

    private var phase1ID: [UInt8] {
        [configuration.localID.type, 0, 0, 0] + configuration.localID.data
    }

    private func sendFirst() {
        let aggressive = configuration.mode == .aggressive
        let group = configuration.dhGroups[min(groupIndex, configuration.dhGroups.count - 1)]
        let sa = IKEv1SA(protocolID: IKEv1SA.protocolISAKMP, spi: [],
                         transforms: phase1Transforms(groups: aggressive ? [group] : configuration.dhGroups))
        let keyPair = group.makeKeyPair()
        let nonce = randomBytes(32)
        var payloads = [IKEv1Payload(type: IKEv1PayloadType.sa, body: sa.body)]
        if aggressive {
            payloads += [IKEv1Payload(type: IKEv1PayloadType.ke, body: keyPair.publicValue),
                         IKEv1Payload(type: IKEv1PayloadType.nonce, body: nonce),
                         IKEv1Payload(type: IKEv1PayloadType.id, body: phase1ID)]
        }
        payloads += Self.vendorIDs.map { IKEv1Payload(type: IKEv1PayloadType.vendorID, body: $0) }
        phase = .phase1(Phase1State(keyPair: keyPair, nonce: nonce, saBody: sa.body, idBody: phase1ID))
        let header = IKEv1Header(initiatorCookie: cookieI, responderCookie: 0,
                                 exchange: aggressive ? IKEv1Header.aggressive : IKEv1Header.main, flags: 0, messageID: 0)
        transmit(messageID: 0, exchange: header.exchange, bytes: IKEv1Message.encode(header, payloads: payloads)) { [self] message, _ in
            if aggressive { try handleAggressiveResponse(message) } else { try handleMainModeResponse(message) }
        }
    }

    /// 选回来的第一阶段变换 → 算法。
    private func phase1Suite(_ transform: IKEv1SA.Transform) throws -> (EncryptionAlgorithm, IKEv1Hash, DHGroup) {
        guard let encryptionID = transform.value(1), let hashID = transform.value(2), let groupID = transform.value(4),
              let hash = IKEv1Hash(rawValue: UInt16(hashID)), let group = DHGroup(rawValue: UInt16(groupID)) else {
            throw IPSecError.invalidProposalReply
        }
        let encryption: EncryptionAlgorithm
        switch encryptionID {
        case 7: encryption = .aesCBC(keyBits: Int(transform.value(14) ?? 128))
        case 5: encryption = .tripleDES
        default: throw IPSecError.invalidProposalReply
        }
        return (encryption, hash, group)
    }

    private func chosenTransform(_ message: IKEv1Message.Decoded) throws -> IKEv1SA.Transform {
        guard let body = message.first(IKEv1PayloadType.sa), let transform = try IKEv1SA(body: body).transforms.first else {
            throw IPSecError.invalidProposalReply
        }
        return transform
    }

    private func noteVendorIDs(_ message: IKEv1Message.Decoded) {
        if message.all(IKEv1PayloadType.vendorID).contains(Self.dpdVendorID) { peerSupportsDPD = true }
    }

    private func handleAggressiveResponse(_ message: IKEv1Message.Decoded) throws {
        guard case .phase1(let state) = phase else { return }
        noteVendorIDs(message)
        let transform = try chosenTransform(message)
        let (encryption, hash, group) = try phase1Suite(transform)
        guard group == state.keyPair.group, let ke = message.first(IKEv1PayloadType.ke),
              let nonceR = message.first(IKEv1PayloadType.nonce), let idR = message.first(IKEv1PayloadType.id),
              let hashR = message.first(IKEv1PayloadType.hash) else {
            throw IPSecError.malformed("Aggressive Mode 回复缺载荷")
        }
        cookieR = message.header.responderCookie
        let shared = try state.keyPair.sharedSecret(peerPublicValue: ke)
        let keys = IKEv1Phase1Keys.derive(hash: hash, encryption: encryption, psk: configuration.presharedKey,
                                          sharedSecret: shared, nonceI: state.nonce, nonceR: nonceR,
                                          cookieI: cookieI, cookieR: cookieR)
        let gi = state.keyPair.publicValue
        guard constantTimeEqual(hashResponder(keys, gi: gi, gr: ke, sa: state.saBody, idR: idR), hashR) else {
            // 组名对不上或组密码不对：服务器用它那边的密钥算的 HASH_R。
            throw IPSecError.authenticationFailed
        }
        self.keys = keys
        natt = true
        let iv = Array(hash.digest(gi + ke).prefix(encryption.blockSize))
        let payloads = [IKEv1Payload(type: IKEv1PayloadType.hash,
                                     body: hashInitiator(keys, gi: gi, gr: ke, sa: state.saBody, idI: state.idBody))]
            + natDetection(keys)
        let header = IKEv1Header(initiatorCookie: cookieI, responderCookie: cookieR, exchange: IKEv1Header.aggressive,
                                 flags: 0, messageID: 0)
        let (bytes, lastBlock) = try IKEv1Message.encodeEncrypted(header, payloads: payloads, cipher: keys.cipher, iv: iv)
        phase1IV = lastBlock
        answered[0] = bytes
        send(bytes, natt)
        phase1Done()
    }

    private func handleMainModeResponse(_ message: IKEv1Message.Decoded) throws {
        guard case .phase1(var state) = phase else { return }
        noteVendorIDs(message)
        switch state.mainModeStep {
        case 0:
            // 第二条：服务器选的变换。按它的组发 KE。
            let transform = try chosenTransform(message)
            let (_, _, group) = try phase1Suite(transform)
            cookieR = message.header.responderCookie
            if group != state.keyPair.group { state.keyPair = group.makeKeyPair() }
            state.chosen = transform
            state.mainModeStep = 1
            phase = .phase1(state)
            let payloads = [IKEv1Payload(type: IKEv1PayloadType.ke, body: state.keyPair.publicValue),
                            IKEv1Payload(type: IKEv1PayloadType.nonce, body: state.nonce)]
                + natDetection(nil, hash: try phase1Suite(transform).1)
            let header = IKEv1Header(initiatorCookie: cookieI, responderCookie: cookieR, exchange: IKEv1Header.main,
                                     flags: 0, messageID: 0)
            transmit(messageID: 0, exchange: IKEv1Header.main, bytes: IKEv1Message.encode(header, payloads: payloads)) {
                [self] message, _ in try handleMainModeResponse(message)
            }
        case 1:
            // 第四条：KE、Nr。算密钥，第五条（加密）发身份与 HASH_I。
            guard let transform = state.chosen, let ke = message.first(IKEv1PayloadType.ke),
                  let nonceR = message.first(IKEv1PayloadType.nonce) else {
                throw IPSecError.malformed("Main Mode 第四条缺载荷")
            }
            let (encryption, hash, _) = try phase1Suite(transform)
            let shared = try state.keyPair.sharedSecret(peerPublicValue: ke)
            let keys = IKEv1Phase1Keys.derive(hash: hash, encryption: encryption, psk: configuration.presharedKey,
                                              sharedSecret: shared, nonceI: state.nonce, nonceR: nonceR,
                                              cookieI: cookieI, cookieR: cookieR)
            self.keys = keys
            natt = true
            let gi = state.keyPair.publicValue
            let iv = Array(hash.digest(gi + ke).prefix(encryption.blockSize))
            let payloads = [IKEv1Payload(type: IKEv1PayloadType.id, body: state.idBody),
                            IKEv1Payload(type: IKEv1PayloadType.hash,
                                         body: hashInitiator(keys, gi: gi, gr: ke, sa: state.saBody, idI: state.idBody))]
            let header = IKEv1Header(initiatorCookie: cookieI, responderCookie: cookieR, exchange: IKEv1Header.main,
                                     flags: 0, messageID: 0)
            let (bytes, lastBlock) = try IKEv1Message.encodeEncrypted(header, payloads: payloads, cipher: keys.cipher, iv: iv)
            exchangeIVs[0] = lastBlock
            state.mainModeStep = 2
            state.chosen = transform
            state.lastSentFinal = ke // 记下 g^xr，第六条核 HASH_R 用
            phase = .phase1(state)
            transmit(messageID: 0, exchange: IKEv1Header.main, bytes: bytes) { [self] message, _ in
                try handleMainModeResponse(message)
            }
        default:
            // 第六条：服务器的身份与 HASH_R。
            guard let keys, let gr = state.lastSentFinal, let idR = message.first(IKEv1PayloadType.id),
                  let hashR = message.first(IKEv1PayloadType.hash) else {
                throw IPSecError.malformed("Main Mode 第六条缺载荷")
            }
            guard constantTimeEqual(hashResponder(keys, gi: state.keyPair.publicValue, gr: gr, sa: state.saBody, idR: idR),
                                    hashR) else {
                throw IPSecError.authenticationFailed
            }
            phase1IV = message.lastBlock ?? phase1IV
            exchangeIVs[0] = nil
            phase1Done()
        }
    }

    /// HASH_I = prf(SKEYID, g^xi | g^xr | CKY-I | CKY-R | SAi_b | IDii_b)。
    private func hashInitiator(_ keys: IKEv1Phase1Keys, gi: [UInt8], gr: [UInt8], sa: [UInt8], idI: [UInt8]) -> [UInt8] {
        var data = gi + gr
        data.appendU64(cookieI)
        data.appendU64(cookieR)
        return keys.hash.prf(key: keys.skeyid, data: data + sa + idI)
    }

    /// HASH_R = prf(SKEYID, g^xr | g^xi | CKY-R | CKY-I | SAi_b | IDir_b)。
    private func hashResponder(_ keys: IKEv1Phase1Keys, gi: [UInt8], gr: [UInt8], sa: [UInt8], idR: [UInt8]) -> [UInt8] {
        var data = gr + gi
        data.appendU64(cookieR)
        data.appendU64(cookieI)
        return keys.hash.prf(key: keys.skeyid, data: data + sa + idR)
    }

    /// NAT-D（RFC 3947）：第一个是服务器的地址端口，第二个本该是我们的，故意填随机值让双方都认为有 NAT，ESP 走 UDP。
    private func natDetection(_ keys: IKEv1Phase1Keys?, hash: IKEv1Hash? = nil) -> [IKEv1Payload] {
        let hash = keys?.hash ?? hash ?? .sha1
        var data: [UInt8] = []
        data.appendU64(cookieI)
        data.appendU64(cookieR)
        if case .v4(let v4) = configuration.server {
            withUnsafeBytes(of: v4.address.sin_addr) { data += $0 }
        }
        data.appendU16(UInt16(configuration.server.port ?? 500))
        return [IKEv1Payload(type: IKEv1PayloadType.natD, body: hash.digest(data)),
                IKEv1Payload(type: IKEv1PayloadType.natD, body: randomBytes(hash.digest([]).count))]
    }

    private func phase1Done() {
        logger.debug("IKEv1 第一阶段完成")
        if configuration.xauth != nil {
            // 服务器会主动发 XAuth 的请求；等不到就算没回应。
            phase = .xauth
            pending?.timer?.cancel()
            pending = nil
            let timeout = configuration.initialRetransmit * Int64(1 << min(configuration.retransmitCount, 6))
            _ = eventLoop.scheduleTask(in: timeout) { [weak self] in
                guard let self, case .xauth = phase else { return }
                terminate(.noResponse)
            }
        } else {
            startModeConfig()
        }
    }

    // MARK: - XAuth 与 Mode Config（Transaction 交换）

    private static let cfgRequest: UInt8 = 1, cfgReply: UInt8 = 2, cfgSet: UInt8 = 3, cfgAck: UInt8 = 4
    private static let attrAddress: UInt16 = 1, attrDNS: UInt16 = 3
    private static let xauthType: UInt16 = 16520, xauthUser: UInt16 = 16521, xauthPassword: UInt16 = 16522
    private static let xauthStatus: UInt16 = 16527

    private func startModeConfig() {
        phase = .modeConfig
        let attributes = [IKEv1Attribute.long(Self.attrAddress, []), .long(Self.attrDNS, [])]
        var body: [UInt8] = [Self.cfgRequest, 0]
        body.appendU16(UInt16.random(in: 1 ... .max))
        body += IKEv1Attribute.encode(attributes)
        do {
            try sendRequest(exchange: IKEv1Header.transaction,
                            payloads: [IKEv1Payload(type: IKEv1PayloadType.attribute, body: body)]) { [self] message in
                try handleConfiguration(message)
            }
        } catch {
            fail(error)
        }
    }

    /// 服务器给的地址、DNS（回复我们的请求，或主动 SET 过来）。
    private func applyConfiguration(_ attributes: [IKEv1Attribute]) throws {
        guard let address = attributes.first(where: { $0.baseType == Self.attrAddress && $0.value.count == 4 }) else {
            throw IPSecError.noVirtualAddress
        }
        let dns = attributes.filter { $0.baseType == Self.attrDNS && $0.value.count == 4 }.map { IPv4Address(bytes: $0.value) }
        parameters = IPSecTunnelParameters(virtualAddress: IPv4Address(bytes: address.value), dnsServers: dns,
                                           remoteSelectors: [.any])
    }

    private func handleConfiguration(_ message: IKEv1Message.Decoded) throws {
        guard let body = message.first(IKEv1PayloadType.attribute), body.count >= 4, body[0] == Self.cfgReply else {
            throw IPSecError.malformed("Mode Config 回复")
        }
        try applyConfiguration(try IKEv1Attribute.decode(body[4...]))
        startQuickMode()
    }

    /// 服务器发起的 Transaction：XAuth 的请求 / 结果，或推过来的配置。
    private func handlePeerTransaction(_ message: IKEv1Message.Decoded) throws {
        guard let body = message.first(IKEv1PayloadType.attribute), body.count >= 4 else { return }
        let type = body[0]
        let identifier = Array(body[2..<4])
        let attributes = try IKEv1Attribute.decode(body[4...])
        var reply: [IKEv1Attribute] = []
        var replyType = Self.cfgAck
        var after: (() -> Void)?
        switch type {
        case Self.cfgRequest:
            guard let xauth = configuration.xauth else { throw IPSecError.notify(0) }
            replyType = Self.cfgReply
            for attribute in attributes {
                switch attribute.baseType {
                case Self.xauthType: reply.append(.short(Self.xauthType, 0))
                case Self.xauthUser: reply.append(.long(Self.xauthUser, Array(xauth.username.utf8)))
                case Self.xauthPassword: reply.append(.long(Self.xauthPassword, Array(xauth.password.utf8)))
                default: break
                }
            }
        case Self.cfgSet:
            if let status = attributes.first(where: { $0.baseType == Self.xauthStatus }) {
                reply.append(.short(Self.xauthStatus, UInt16(status.number)))
                if status.number == 1 {
                    after = { [self] in if case .xauth = phase { startModeConfig() } }
                } else {
                    after = { [self] in terminate(.authenticationFailed) }
                }
            } else {
                // 推过来的配置（push 模式）：照收，回 ACK 后建第二阶段。
                try applyConfiguration(attributes)
                reply = attributes.map { IKEv1Attribute(type: $0.type & 0x7FFF, value: []) }
                after = { [self] in
                    if case .modeConfig = phase { pending?.timer?.cancel(); pending = nil }
                    if case .xauth = phase {} else { startQuickMode() }
                }
            }
        default:
            return
        }
        var replyBody: [UInt8] = [replyType, 0] + identifier
        replyBody += IKEv1Attribute.encode(reply)
        try respond(to: message, payloads: [IKEv1Payload(type: IKEv1PayloadType.attribute, body: replyBody)])
        after?()
    }

    // MARK: - 第二阶段（Quick Mode）

    private static let espSuites: [(id: UInt8, bits: UInt16?, auth: UInt16, suite: ESPSuite)] = [
        (12, 256, 5, ESPSuite(encryption: .aesCBC(keyBits: 256), integrity: .hmacSHA256_128, dh: nil)),
        (12, 128, 5, ESPSuite(encryption: .aesCBC(keyBits: 128), integrity: .hmacSHA256_128, dh: nil)),
        (12, 256, 2, ESPSuite(encryption: .aesCBC(keyBits: 256), integrity: .hmacSHA1_96, dh: nil)),
        (12, 128, 2, ESPSuite(encryption: .aesCBC(keyBits: 128), integrity: .hmacSHA1_96, dh: nil)),
        (3, nil, 2, ESPSuite(encryption: .tripleDES, integrity: .hmacSHA1_96, dh: nil)),
    ]

    private var lifetimeSeconds: UInt32 { UInt32(max(10, configuration.childLifetime.nanoseconds / 1_000_000_000)) }

    private func espTransform(number: UInt8, id: UInt8, bits: UInt16?, auth: UInt16) -> IKEv1SA.Transform {
        var lifetime: [UInt8] = []
        lifetime.appendU32(lifetimeSeconds)
        var attributes: [IKEv1Attribute] = [.short(1, 1), .long(2, lifetime), .short(4, 3), .short(5, auth)]
        if let bits { attributes.append(.short(6, bits)) }
        return IKEv1SA.Transform(number: number, id: id, attributes: attributes)
    }

    private func espSuite(_ transform: IKEv1SA.Transform) -> ESPSuite? {
        guard transform.value(4).map({ $0 == 3 || $0 == 61443 }) ?? false else { return nil }
        let bits = transform.value(6).map(UInt16.init)
        return Self.espSuites.first {
            $0.id == transform.id && UInt32($0.auth) == transform.value(5) && ($0.bits == nil || $0.bits == bits)
        }?.suite
    }

    private var quickModeIDs: [IKEv1Payload] {
        guard let parameters else { return [] }
        return [IKEv1Payload(type: IKEv1PayloadType.id, body: [1, 0, 0, 0] + parameters.virtualAddress.bytes),
                IKEv1Payload(type: IKEv1PayloadType.id, body: [4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])]
    }

    private func startQuickMode() {
        if case .established = phase {} else { phase = .quickMode }
        let ourSPI = UInt32.random(in: 0x100 ... .max)
        var spi: [UInt8] = []
        spi.appendU32(ourSPI)
        let transforms = Self.espSuites.enumerated().map {
            espTransform(number: UInt8($0.offset + 1), id: $0.element.id, bits: $0.element.bits, auth: $0.element.auth)
        }
        let nonce = randomBytes(32)
        let sa = IKEv1SA(protocolID: IKEv1SA.protocolESP, spi: spi, transforms: transforms)
        let payloads = [IKEv1Payload(type: IKEv1PayloadType.sa, body: sa.body),
                        IKEv1Payload(type: IKEv1PayloadType.nonce, body: nonce)] + quickModeIDs
        do {
            try sendRequest(exchange: IKEv1Header.quick, payloads: payloads, hashPrefixIncludesNonce: nil) { [self] message in
                try handleQuickModeResponse(message, nonceI: nonce, ourSPI: ourSPI)
            }
        } catch {
            fail(error)
        }
    }

    private func handleQuickModeResponse(_ message: IKEv1Message.Decoded, nonceI: [UInt8], ourSPI: UInt32) throws {
        guard let keys, let hash = message.first(IKEv1PayloadType.hash) else { throw IPSecError.malformed("Quick Mode 缺 HASH") }
        var midBytes: [UInt8] = []
        midBytes.appendU32(message.header.messageID)
        // HASH(2) = prf(SKEYID_a, M-ID | Ni_b | SA | Nr [| KE] [| IDci | IDcr])
        guard constantTimeEqual(keys.hash.prf(key: keys.skeyidA, data: midBytes + nonceI + message.afterHash), hash) else {
            throw IPSecError.peerAuthenticationFailed
        }
        guard let saBody = message.first(IKEv1PayloadType.sa), let nonceR = message.first(IKEv1PayloadType.nonce) else {
            throw IPSecError.malformed("Quick Mode 回复缺载荷")
        }
        let sa = try IKEv1SA(body: saBody)
        guard sa.spi.count == 4, let transform = sa.transforms.first, let suite = espSuite(transform) else {
            throw IPSecError.invalidProposalReply
        }
        let peerSPI = sa.spi.u32(at: 0)
        // HASH(3) = prf(SKEYID_a, 0 | M-ID | Ni_b | Nr_b)，这一条没有回应。
        let hash3 = keys.hash.prf(key: keys.skeyidA, data: [0] + midBytes + nonceI + nonceR)
        let header = IKEv1Header(initiatorCookie: cookieI, responderCookie: cookieR, exchange: IKEv1Header.quick,
                                 flags: 0, messageID: message.header.messageID)
        let iv = exchangeIVs[message.header.messageID] ?? []
        let (bytes, _) = try IKEv1Message.encodeEncrypted(header, payloads: [IKEv1Payload(type: IKEv1PayloadType.hash,
                                                                                          body: hash3)],
                                                          cipher: keys.cipher, iv: iv)
        answered[message.header.messageID] = bytes
        exchangeIVs[message.header.messageID] = nil
        send(bytes, natt)
        install(suite: suite, sharedSecret: nil, nonceI: nonceI, nonceR: nonceR, ourSPI: ourSPI, peerSPI: peerSPI,
                lifetime: transform.value(2), weInitiated: true)
    }

    /// 装 ESP SA（两个方向各自按自己的 SPI 算 KEYMAT）。
    private func install(suite: ESPSuite, sharedSecret: [UInt8]?, nonceI: [UInt8], nonceR: [UInt8],
                         ourSPI: UInt32, peerSPI: UInt32, lifetime: UInt32?, weInitiated: Bool) {
        guard let keys else { return }
        let encLength = suite.encryption.keyMaterialLength
        let integLength = suite.integrity?.keyLength ?? 0
        func material(_ spi: UInt32) -> (enc: [UInt8], integ: [UInt8]) {
            let bytes = keys.keymat(sharedSecret: sharedSecret, protocolID: IKEv1SA.protocolESP, spi: spi,
                                    nonceI: nonceI, nonceR: nonceR, length: encLength + integLength)
            return (Array(bytes.prefix(encLength)), Array(bytes.suffix(integLength)))
        }
        let inbound = material(ourSPI)
        let outbound = material(peerSPI)
        let sa = ESPSecurityAssociation(
            encryption: suite.encryption, integrity: suite.integrity,
            outbound: .init(spi: peerSPI, encryptionKey: outbound.enc, integrityKey: outbound.integ),
            inbound: .init(spi: ourSPI, encryptionKey: inbound.enc, integrityKey: inbound.integ))
        let previous = childSAs.keys.filter { $0 != ourSPI }
        childSAs[ourSPI] = peerSPI
        let first: Bool
        if case .established = phase { first = false } else { first = true }
        phase = .established
        if first, let parameters {
            startDeadPeerDetection()
            events(.established(parameters))
        }
        events(.childSAInstalled(sa))
        // 我们重协商出来的新 SA 装上后，过一会儿删旧的（给在路上的包留时间）。服务器发起的由它删。
        if !first, weInitiated {
            _ = eventLoop.scheduleTask(in: .seconds(5)) { [weak self] in
                for spi in previous { self?.deleteChildSA(inboundSPI: spi) }
            }
        }
        scheduleRekey(lifetime: lifetime)
    }

    private func scheduleRekey(lifetime: UInt32?) {
        rekeyTimer?.cancel()
        let seconds = Int64(min(lifetime ?? lifetimeSeconds, lifetimeSeconds))
        rekeyTimer = eventLoop.scheduleTask(in: .seconds(seconds * 85 / 100)) { [weak self] in
            guard let self, case .established = phase, pending == nil else { return }
            startQuickMode()
        }
    }

    /// 服务器发起的 Quick Mode（它在重协商）。
    private func handlePeerQuickMode(_ message: IKEv1Message.Decoded) throws {
        guard let keys, let hash = message.first(IKEv1PayloadType.hash) else { return }
        var midBytes: [UInt8] = []
        midBytes.appendU32(message.header.messageID)
        if let peer = peerQuickModes[message.header.messageID] {
            // 第三条：HASH(3)。
            guard constantTimeEqual(keys.hash.prf(key: keys.skeyidA, data: [0] + midBytes + peer.nonceI + peer.nonceR), hash) else {
                return
            }
            peerQuickModes[message.header.messageID] = nil
            exchangeIVs[message.header.messageID] = nil
            install(suite: peer.suite, sharedSecret: peer.sharedSecret, nonceI: peer.nonceI, nonceR: peer.nonceR,
                    ourSPI: peer.ourSPI, peerSPI: peer.peerSPI, lifetime: nil, weInitiated: false)
            return
        }
        guard constantTimeEqual(keys.hash.prf(key: keys.skeyidA, data: midBytes + message.afterHash), hash),
              let saBody = message.first(IKEv1PayloadType.sa), let nonceI = message.first(IKEv1PayloadType.nonce) else {
            return
        }
        let sa = try IKEv1SA(body: saBody)
        guard sa.spi.count == 4, let transform = sa.transforms.first(where: { espSuite($0) != nil }),
              var suite = espSuite(transform) else {
            return
        }
        var sharedSecret: [UInt8]?
        var payloadsAfterSA: [IKEv1Payload] = []
        let nonceR = randomBytes(32)
        payloadsAfterSA.append(IKEv1Payload(type: IKEv1PayloadType.nonce, body: nonceR))
        if let groupID = transform.value(3) {
            guard let group = DHGroup(rawValue: UInt16(groupID)), let ke = message.first(IKEv1PayloadType.ke) else { return }
            let pair = group.makeKeyPair()
            sharedSecret = try pair.sharedSecret(peerPublicValue: ke)
            suite.dh = group
            payloadsAfterSA.append(IKEv1Payload(type: IKEv1PayloadType.ke, body: pair.publicValue))
        }
        let ids = message.payloads.filter { $0.type == IKEv1PayloadType.id }
        let ourSPI = UInt32.random(in: 0x100 ... .max)
        var spi: [UInt8] = []
        spi.appendU32(ourSPI)
        let reply = IKEv1SA(protocolID: IKEv1SA.protocolESP, spi: spi, transforms: [transform])
        let rest = [IKEv1Payload(type: IKEv1PayloadType.sa, body: reply.body)] + payloadsAfterSA + ids
        // HASH(2) = prf(SKEYID_a, M-ID | Ni_b | SA | Nr [| KE] [| IDci | IDcr])
        let hash2 = keys.hash.prf(key: keys.skeyidA, data: midBytes + nonceI + IKEv1Message.encodeChain(rest))
        peerQuickModes[message.header.messageID] = PeerQuickMode(nonceI: nonceI, nonceR: nonceR, suite: suite,
                                                                 peerSPI: sa.spi.u32(at: 0), ourSPI: ourSPI,
                                                                 sharedSecret: sharedSecret)
        try respond(to: message, payloads: [IKEv1Payload(type: IKEv1PayloadType.hash, body: hash2)] + rest, includeHash: false)
    }

    // MARK: - Informational（存活检测、删除）

    private func handleInformational(_ message: IKEv1Message.Decoded) throws {
        if let keys, message.header.isEncrypted {
            guard let hash = message.first(IKEv1PayloadType.hash) else { return }
            var midBytes: [UInt8] = []
            midBytes.appendU32(message.header.messageID)
            guard constantTimeEqual(keys.hash.prf(key: keys.skeyidA, data: midBytes + message.afterHash), hash) else { return }
        }
        for body in message.all(IKEv1PayloadType.notification) {
            var r = ByteReader(body)
            _ = try r.u32()
            _ = try r.u8()
            let spiSize = Int(try r.u8())
            let type = try r.u16()
            _ = try r.take(spiSize)
            let data = r.rest()
            switch type {
            case 36136: // R-U-THERE
                sendInformational(notify: 36137, data: data)
            case 36137: // R-U-THERE-ACK
                if data.count == 4, data.u32(at: 0) == dpd?.sequence { dpd = nil }
            case 14:
                failDuringSetup(.noProposalChosen)
            case 18, 23, 24:
                failDuringSetup(.authenticationFailed)
            case 1..<8192:
                failDuringSetup(.notify(type))
            default:
                break
            }
        }
        for body in message.all(IKEv1PayloadType.delete) {
            var r = ByteReader(body)
            _ = try r.u32()
            let protocolID = try r.u8()
            let spiSize = Int(try r.u8())
            let count = Int(try r.u16())
            if protocolID == IKEv1SA.protocolISAKMP {
                terminate(.deletedByPeer)
                return
            }
            for _ in 0..<count {
                let spi = try r.take(spiSize)
                guard spi.count == 4 else { continue }
                let outbound = spi.u32(at: 0)
                if let entry = childSAs.first(where: { $0.value == outbound }) {
                    childSAs[entry.key] = nil
                    events(.childSARemoved(inboundSPI: entry.key))
                }
            }
            if childSAs.isEmpty, case .established = phase { terminate(.deletedByPeer) }
        }
    }

    /// 建立过程中收到错误通知：结束；已经建好了就只记一笔。
    private func failDuringSetup(_ error: IPSecError) {
        if case .established = phase {
            logger.debug("IKEv1 通知：\(error)")
            return
        }
        terminate(error)
    }

    private func sendInformational(notify type: UInt16? = nil, data: [UInt8] = [], delete: (UInt8, [[UInt8]])? = nil) {
        guard let keys else { return }
        let messageID = UInt32.random(in: 1 ... .max)
        var body: [UInt8] = []
        let payload: IKEv1Payload
        if let type {
            body.appendU32(1)
            body += [IKEv1SA.protocolISAKMP, 16]
            body.appendU16(type)
            body.appendU64(cookieI)
            body.appendU64(cookieR)
            payload = IKEv1Payload(type: IKEv1PayloadType.notification, body: body + data)
        } else if let (protocolID, spis) = delete {
            body.appendU32(1)
            body += [protocolID, UInt8(spis.first?.count ?? 0)]
            body.appendU16(UInt16(spis.count))
            payload = IKEv1Payload(type: IKEv1PayloadType.delete, body: body + spis.flatMap { $0 })
        } else {
            return
        }
        var midBytes: [UInt8] = []
        midBytes.appendU32(messageID)
        let hash = keys.hash.prf(key: keys.skeyidA, data: midBytes + IKEv1Message.encodeChain([payload]))
        let header = IKEv1Header(initiatorCookie: cookieI, responderCookie: cookieR, exchange: IKEv1Header.informational,
                                 flags: 0, messageID: messageID)
        guard let (bytes, _) = try? IKEv1Message.encodeEncrypted(
            header, payloads: [IKEv1Payload(type: IKEv1PayloadType.hash, body: hash), payload],
            cipher: keys.cipher, iv: initialIV(messageID: messageID, keys: keys)) else { return }
        send(bytes, natt)
    }

    private func deleteChildSA(inboundSPI: UInt32) {
        guard childSAs.removeValue(forKey: inboundSPI) != nil else { return }
        var spi: [UInt8] = []
        spi.appendU32(inboundSPI)
        sendInformational(delete: (IKEv1SA.protocolESP, [spi]))
        events(.childSARemoved(inboundSPI: inboundSPI))
    }

    private func startDeadPeerDetection() {
        guard peerSupportsDPD else { return }
        let interval = configuration.deadPeerInterval
        let tick = TimeAmount.nanoseconds(interval.nanoseconds / 4)
        dpdTask = eventLoop.scheduleRepeatedTask(initialDelay: tick, delay: tick) { [weak self] _ in
            self?.deadPeerTick()
        }
    }

    func noteInboundTraffic() { lastHeardFromPeer = .now() }

    private func deadPeerTick() {
        guard case .established = phase else { return }
        let now = NIODeadline.now()
        if var outstanding = dpd {
            guard now >= outstanding.deadline else { return }
            outstanding.attempt += 1
            guard outstanding.attempt <= configuration.retransmitCount else {
                terminate(.deadPeer)
                return
            }
            outstanding.deadline = now + configuration.initialRetransmit * Int64(1 << min(outstanding.attempt, 10))
            dpd = outstanding
            sendDPD(outstanding.sequence)
            return
        }
        guard now - lastHeardFromPeer >= configuration.deadPeerInterval else { return }
        dpdSequence &+= 1
        dpd = (dpdSequence, 0, now + configuration.initialRetransmit)
        sendDPD(dpdSequence)
    }

    private func sendDPD(_ sequence: UInt32) {
        var data: [UInt8] = []
        data.appendU32(sequence)
        sendInformational(notify: 36136, data: data)
    }

    // MARK: - 收包

    func receive(_ bytes: [UInt8]) {
        eventLoop.preconditionInEventLoop()
        guard !isTerminated, let (header, _) = try? IKEv1Message.decodeHeader(bytes),
              header.initiatorCookie == cookieI, cookieR == 0 || header.responderCookie == cookieR else { return }
        lastHeardFromPeer = .now()
        let messageID = header.messageID
        // 对端把它发过的一条原样重发（没收到我们的回应）：把我们的回应原样再发一次。
        // 按整条字节比：加密报文的 IV 链已经往前走了，重新解会解错。
        if lastReceived[messageID] == bytes {
            if let answer = answered[messageID] { send(answer, natt) }
            return
        }
        lastReceived[messageID] = bytes
        if lastReceived.count > 16, let oldest = lastReceived.keys.first(where: { $0 != messageID }) {
            lastReceived[oldest] = nil
        }
        let iv = header.isEncrypted ? ivForReceiving(header) : nil
        let message: IKEv1Message.Decoded
        do {
            message = try IKEv1Message.decode(bytes, cipher: keys?.cipher, iv: iv)
        } catch {
            logger.debug("丢弃解不开的 IKEv1 报文：\(error)")
            return
        }
        if header.isEncrypted, let lastBlock = message.lastBlock, header.exchange != IKEv1Header.informational {
            if messageID == 0 { phase1IV = lastBlock }
            exchangeIVs[messageID] = lastBlock
        }
        do {
            if let pending, pending.messageID == messageID, pending.exchange == header.exchange {
                pending.timer?.cancel()
                self.pending = nil
                try pending.handler(message, bytes)
                return
            }
            switch header.exchange {
            case IKEv1Header.informational:
                try handleInformational(message)
            case IKEv1Header.transaction:
                try handlePeerTransaction(message)
            case IKEv1Header.quick:
                try handlePeerQuickMode(message)
            default:
                break
            }
        } catch let error as IPSecError {
            terminate(error)
        } catch {
            terminate(.malformed(String(describing: error)))
        }
    }

    private func ivForReceiving(_ header: IKEv1Header) -> [UInt8]? {
        guard let keys else { return nil }
        if header.messageID == 0 { return exchangeIVs[0] ?? phase1IV }
        if header.exchange == IKEv1Header.informational { return initialIV(messageID: header.messageID, keys: keys) }
        return exchangeIVs[header.messageID] ?? initialIV(messageID: header.messageID, keys: keys)
    }

    /// 新交换的 IV = hash(第一阶段最后的 CBC 块 | M-ID)。
    private func initialIV(messageID: UInt32, keys: IKEv1Phase1Keys) -> [UInt8] {
        var data = phase1IV
        data.appendU32(messageID)
        return Array(keys.hash.digest(data).prefix(keys.cipher.algorithm.blockSize))
    }

    private var isTerminated: Bool { if case .terminated = phase { true } else { false } }

    // MARK: - 发送

    /// 回对端的请求：同一个 M-ID，IV 接着它那条的最后一块。
    private func respond(to message: IKEv1Message.Decoded, payloads: [IKEv1Payload], includeHash: Bool = true) throws {
        guard let keys else { return }
        let messageID = message.header.messageID
        var midBytes: [UInt8] = []
        midBytes.appendU32(messageID)
        let full = includeHash
            ? [IKEv1Payload(type: IKEv1PayloadType.hash,
                            body: keys.hash.prf(key: keys.skeyidA, data: midBytes + IKEv1Message.encodeChain(payloads)))]
                + payloads
            : payloads
        let header = IKEv1Header(initiatorCookie: cookieI, responderCookie: cookieR, exchange: message.header.exchange,
                                 flags: 0, messageID: messageID)
        let iv = exchangeIVs[messageID] ?? initialIV(messageID: messageID, keys: keys)
        let (bytes, lastBlock) = try IKEv1Message.encodeEncrypted(header, payloads: full, cipher: keys.cipher, iv: iv)
        exchangeIVs[messageID] = lastBlock
        answered[messageID] = bytes
        if answered.count > 16, let oldest = answered.keys.first(where: { $0 != messageID }) { answered[oldest] = nil }
        send(bytes, natt)
    }

    /// 发起一个新交换（Transaction / Quick Mode），HASH(1) = prf(SKEYID_a, M-ID | 后面的载荷)。
    private func sendRequest(exchange: UInt8, payloads: [IKEv1Payload], hashPrefixIncludesNonce: [UInt8]? = nil,
                             handler: @escaping (IKEv1Message.Decoded) throws -> Void) throws {
        guard let keys else { return }
        let messageID = UInt32.random(in: 1 ... .max)
        var midBytes: [UInt8] = []
        midBytes.appendU32(messageID)
        let hash = keys.hash.prf(key: keys.skeyidA, data: midBytes + IKEv1Message.encodeChain(payloads))
        let header = IKEv1Header(initiatorCookie: cookieI, responderCookie: cookieR, exchange: exchange, flags: 0,
                                 messageID: messageID)
        let (bytes, lastBlock) = try IKEv1Message.encodeEncrypted(
            header, payloads: [IKEv1Payload(type: IKEv1PayloadType.hash, body: hash)] + payloads,
            cipher: keys.cipher, iv: initialIV(messageID: messageID, keys: keys))
        exchangeIVs[messageID] = lastBlock
        transmit(messageID: messageID, exchange: exchange, bytes: bytes) { [self] message, _ in
            // 回应的 HASH(2)：Transaction 是 prf(SKEYID_a, M-ID | 后面的载荷)；Quick Mode 由 handler 自己核。
            if exchange == IKEv1Header.transaction {
                guard let hash = message.first(IKEv1PayloadType.hash),
                      constantTimeEqual(keys.hash.prf(key: keys.skeyidA, data: midBytes + message.afterHash), hash) else {
                    throw IPSecError.peerAuthenticationFailed
                }
                exchangeIVs[messageID] = nil
            }
            try handler(message)
        }
    }

    private func transmit(messageID: UInt32, exchange: UInt8, bytes: [UInt8],
                          handler: @escaping (IKEv1Message.Decoded, [UInt8]) throws -> Void) {
        pending?.timer?.cancel()
        pending = Pending(messageID: messageID, exchange: exchange, bytes: bytes, attempt: 0, timer: nil, handler: handler)
        sendPending()
    }

    private func sendPending() {
        guard var pending else { return }
        send(pending.bytes, natt)
        let delay = configuration.initialRetransmit * Int64(1 << min(pending.attempt, 10))
        pending.timer = eventLoop.scheduleTask(in: delay) { [weak self] in self?.retransmit() }
        self.pending = pending
    }

    private func retransmit() {
        guard var pending else { return }
        pending.attempt += 1
        guard pending.attempt <= configuration.retransmitCount else {
            self.pending = nil
            // Aggressive Mode 第一条没人回：服务器可能只接受别的 DH 组，换一个再试。
            if case .phase1 = phase, configuration.mode == .aggressive, groupIndex + 1 < configuration.dhGroups.count,
               pending.messageID == 0 {
                groupIndex += 1
                cookieI = UInt64.random(in: 1 ... .max)
                sendFirst()
                return
            }
            if case .established = phase { terminate(.deadPeer) } else { terminate(.noResponse) }
            return
        }
        self.pending = pending
        sendPending()
    }

    private func fail(_ error: any Error) {
        terminate(error as? IPSecError ?? .malformed(String(describing: error)))
    }

    func close() {
        eventLoop.preconditionInEventLoop()
        guard !isTerminated else { return }
        if keys != nil {
            for inbound in childSAs.keys {
                var spi: [UInt8] = []
                spi.appendU32(inbound)
                sendInformational(delete: (IKEv1SA.protocolESP, [spi]))
            }
            var cookies: [UInt8] = []
            cookies.appendU64(cookieI)
            cookies.appendU64(cookieR)
            sendInformational(delete: (IKEv1SA.protocolISAKMP, [cookies]))
        }
        terminate(nil)
    }

    private func terminate(_ error: IPSecError?) {
        guard !isTerminated else { return }
        // Aggressive Mode 被拒（服务器回 NO_PROPOSAL_CHOSEN）：先换一个 DH 组再放弃。
        if error == .noProposalChosen, case .phase1 = phase, configuration.mode == .aggressive,
           groupIndex + 1 < configuration.dhGroups.count {
            pending?.timer?.cancel()
            pending = nil
            groupIndex += 1
            cookieI = UInt64.random(in: 1 ... .max)
            cookieR = 0
            sendFirst()
            return
        }
        phase = .terminated
        pending?.timer?.cancel()
        pending = nil
        dpdTask?.cancel()
        rekeyTimer?.cancel()
        if let error { logger.info("IKEv1 结束：\(error)") }
        events(.terminated(error))
    }
}

private func hex(_ text: String) -> [UInt8] {
    stride(from: 0, to: text.count, by: 2).map {
        let start = text.index(text.startIndex, offsetBy: $0)
        return UInt8(text[start..<text.index(start, offsetBy: 2)], radix: 16)!
    }
}
