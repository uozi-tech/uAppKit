/// IKEv2 报文的载荷（RFC 7296 §3）。只建模用得到的字段；其余载荷原样留成 `.unknown`。

public enum IKEv2ExchangeType: UInt8, Sendable {
    case ikeSAInit = 34
    case ikeAuth = 35
    case createChildSA = 36
    case informational = 37
}

enum IKEv2PayloadType: UInt8 {
    case none = 0
    case sa = 33, ke = 34, idi = 35, idr = 36, cert = 37, certreq = 38, auth = 39, nonce = 40
    case notify = 41, delete = 42, vendorID = 43, tsi = 44, tsr = 45, sk = 46, cp = 47, eap = 48
    case skf = 53
}

/// 一个变换（Transform Substructure）。
public struct IKEv2Transform: Hashable, Sendable {
    public enum Kind: UInt8, Sendable { case encryption = 1, prf = 2, integrity = 3, dh = 4, esn = 5 }
    public var kind: Kind
    public var id: UInt16
    /// Key Length 属性（位），只有加密变换用。
    public var keyLength: UInt16?

    public init(_ kind: Kind, _ id: UInt16, keyLength: UInt16? = nil) {
        self.kind = kind
        self.id = id
        self.keyLength = keyLength
    }
}

/// 一个提议（Proposal Substructure）。
public struct IKEv2Proposal: Hashable, Sendable {
    public static let protocolIKE: UInt8 = 1
    public static let protocolESP: UInt8 = 3

    public var number: UInt8
    public var protocolID: UInt8
    public var spi: [UInt8]
    public var transforms: [IKEv2Transform]
}

public struct IKEv2Identification: Hashable, Sendable {
    public static let ipv4: UInt8 = 1
    public static let fqdn: UInt8 = 2
    public static let rfc822: UInt8 = 3
    public static let derASN1DN: UInt8 = 9
    public static let keyID: UInt8 = 11

    public var type: UInt8
    public var data: [UInt8]

    public init(type: UInt8, data: [UInt8]) {
        self.type = type
        self.data = data
    }

    /// 按文字猜类型：IPv4 字面量 → IPV4_ADDR，含 @ → RFC822，否则 FQDN（strongSwan 的规则相同）。
    public init(text: String) {
        if let address = IPv4Address(text) {
            self.init(type: Self.ipv4, data: address.bytes)
        } else if text.contains("@") {
            self.init(type: Self.rfc822, data: Array(text.utf8))
        } else {
            self.init(type: Self.fqdn, data: Array(text.utf8))
        }
    }

    /// ID 载荷的主体（类型 + 3 字节保留 + 数据）：AUTH 的签名里用的就是它。
    var body: [UInt8] { [type, 0, 0, 0] + data }
}

public struct IKEv2Notify: Hashable, Sendable {
    public var protocolID: UInt8
    public var spi: [UInt8]
    public var type: UInt16
    public var data: [UInt8]

    public init(protocolID: UInt8 = 0, spi: [UInt8] = [], type: UInt16, data: [UInt8] = []) {
        self.protocolID = protocolID
        self.spi = spi
        self.type = type
        self.data = data
    }

    /// 编号 < 16384 的是错误通知。
    public var isError: Bool { type < 16384 }
}

/// 通知类型（RFC 7296 §3.10.1 等）。
public enum IKEv2NotifyType {
    public static let unsupportedCriticalPayload: UInt16 = 1
    public static let invalidIKESPI: UInt16 = 4
    public static let invalidMajorVersion: UInt16 = 5
    public static let invalidSyntax: UInt16 = 7
    public static let invalidMessageID: UInt16 = 9
    public static let invalidSPI: UInt16 = 11
    public static let noProposalChosen: UInt16 = 14
    public static let invalidKEPayload: UInt16 = 17
    public static let authenticationFailed: UInt16 = 24
    public static let singlePairRequired: UInt16 = 34
    public static let noAdditionalSAs: UInt16 = 35
    public static let internalAddressFailure: UInt16 = 36
    public static let failedCPRequired: UInt16 = 37
    public static let tsUnacceptable: UInt16 = 38
    public static let invalidSelectors: UInt16 = 39
    public static let temporaryFailure: UInt16 = 43
    public static let childSANotFound: UInt16 = 44
    public static let initialContact: UInt16 = 16384
    public static let natDetectionSourceIP: UInt16 = 16388
    public static let natDetectionDestinationIP: UInt16 = 16389
    public static let cookie: UInt16 = 16390
    public static let useTransportMode: UInt16 = 16391
    public static let rekeySA: UInt16 = 16393
    public static let espTFCPaddingNotSupported: UInt16 = 16394
    public static let nonFirstFragmentsAlso: UInt16 = 16395
    public static let mobikeSupported: UInt16 = 16396
    public static let authLifetime: UInt16 = 16403
    public static let eapOnlyAuthentication: UInt16 = 16417
    public static let fragmentationSupported: UInt16 = 16430
    public static let signatureHashAlgorithms: UInt16 = 16431
}

/// IPv4 流量选择器（TS_IPV4_ADDR_RANGE）。
public struct TrafficSelector: Hashable, Sendable {
    public var ipProtocol: UInt8
    public var startPort: UInt16
    public var endPort: UInt16
    public var start: IPv4Address
    public var end: IPv4Address

    public static let any = TrafficSelector(ipProtocol: 0, startPort: 0, endPort: 65535,
                                            start: IPv4Address(0), end: IPv4Address(0xFFFF_FFFF))

    public init(ipProtocol: UInt8, startPort: UInt16, endPort: UInt16, start: IPv4Address, end: IPv4Address) {
        self.ipProtocol = ipProtocol
        self.startPort = startPort
        self.endPort = endPort
        self.start = start
        self.end = end
    }

    public func contains(_ address: IPv4Address) -> Bool { start.value <= address.value && address.value <= end.value }
}

/// 配置载荷（CP）。
public struct IKEv2Configuration: Hashable, Sendable {
    public static let request: UInt8 = 1
    public static let reply: UInt8 = 2

    public enum Attribute {
        public static let internalIP4Address: UInt16 = 1
        public static let internalIP4Netmask: UInt16 = 2
        public static let internalIP4DNS: UInt16 = 3
        public static let internalIP4Subnet: UInt16 = 13
    }

    public var type: UInt8
    public var attributes: [Pair]

    public struct Pair: Hashable, Sendable {
        public var type: UInt16
        public var value: [UInt8]
    }

    public func values(_ type: UInt16) -> [[UInt8]] { attributes.filter { $0.type == type }.map(\.value) }
}

/// 一个载荷。
public enum IKEv2Payload: Hashable, Sendable {
    case sa([IKEv2Proposal])
    case ke(group: UInt16, data: [UInt8])
    case idi(IKEv2Identification)
    case idr(IKEv2Identification)
    case cert(encoding: UInt8, data: [UInt8])
    case certreq(encoding: UInt8, data: [UInt8])
    case auth(method: UInt8, data: [UInt8])
    case nonce([UInt8])
    case notify(IKEv2Notify)
    case delete(protocolID: UInt8, spis: [[UInt8]])
    case vendorID([UInt8])
    case tsi([TrafficSelector])
    case tsr([TrafficSelector])
    case cp(IKEv2Configuration)
    case eap([UInt8])
    /// 加密载荷原样（解密前）。
    case encrypted(firstInner: UInt8, body: [UInt8])
    case unknown(type: UInt8, critical: Bool, body: [UInt8])

    var type: UInt8 {
        switch self {
        case .sa: IKEv2PayloadType.sa.rawValue
        case .ke: IKEv2PayloadType.ke.rawValue
        case .idi: IKEv2PayloadType.idi.rawValue
        case .idr: IKEv2PayloadType.idr.rawValue
        case .cert: IKEv2PayloadType.cert.rawValue
        case .certreq: IKEv2PayloadType.certreq.rawValue
        case .auth: IKEv2PayloadType.auth.rawValue
        case .nonce: IKEv2PayloadType.nonce.rawValue
        case .notify: IKEv2PayloadType.notify.rawValue
        case .delete: IKEv2PayloadType.delete.rawValue
        case .vendorID: IKEv2PayloadType.vendorID.rawValue
        case .tsi: IKEv2PayloadType.tsi.rawValue
        case .tsr: IKEv2PayloadType.tsr.rawValue
        case .cp: IKEv2PayloadType.cp.rawValue
        case .eap: IKEv2PayloadType.eap.rawValue
        case .encrypted: IKEv2PayloadType.sk.rawValue
        case .unknown(let type, _, _): type
        }
    }

    // MARK: 编码

    var body: [UInt8] {
        var out: [UInt8] = []
        switch self {
        case .sa(let proposals):
            for (index, proposal) in proposals.enumerated() {
                var p: [UInt8] = []
                p.appendU8(index == proposals.count - 1 ? 0 : 2)
                p.appendU8(0)
                p.appendU16(0) // 长度，后面填
                p.appendU8(proposal.number)
                p.appendU8(proposal.protocolID)
                p.appendU8(UInt8(proposal.spi.count))
                p.appendU8(UInt8(proposal.transforms.count))
                p += proposal.spi
                for (t, transform) in proposal.transforms.enumerated() {
                    var tb: [UInt8] = []
                    tb.appendU8(t == proposal.transforms.count - 1 ? 0 : 3)
                    tb.appendU8(0)
                    tb.appendU16(transform.keyLength == nil ? 8 : 12)
                    tb.appendU8(transform.kind.rawValue)
                    tb.appendU8(0)
                    tb.appendU16(transform.id)
                    if let bits = transform.keyLength {
                        tb.appendU16(0x8000 | 14) // TV 格式，属性 14 = Key Length
                        tb.appendU16(bits)
                    }
                    p += tb
                }
                p.setU16(UInt16(p.count), at: 2)
                out += p
            }
        case .ke(let group, let data):
            out.appendU16(group); out.appendU16(0); out += data
        case .idi(let id), .idr(let id):
            out = id.body
        case .cert(let encoding, let data), .certreq(let encoding, let data):
            out.appendU8(encoding); out += data
        case .auth(let method, let data):
            out = [method, 0, 0, 0] + data
        case .nonce(let data), .vendorID(let data), .eap(let data):
            out = data
        case .notify(let n):
            out.appendU8(n.protocolID); out.appendU8(UInt8(n.spi.count)); out.appendU16(n.type)
            out += n.spi + n.data
        case .delete(let protocolID, let spis):
            out.appendU8(protocolID)
            out.appendU8(UInt8(spis.first?.count ?? (protocolID == IKEv2Proposal.protocolIKE ? 0 : 4)))
            out.appendU16(UInt16(spis.count))
            for spi in spis { out += spi }
        case .tsi(let selectors), .tsr(let selectors):
            out.appendU8(UInt8(selectors.count)); out += [0, 0, 0]
            for ts in selectors {
                out.appendU8(7) // TS_IPV4_ADDR_RANGE
                out.appendU8(ts.ipProtocol)
                out.appendU16(16)
                out.appendU16(ts.startPort); out.appendU16(ts.endPort)
                out += ts.start.bytes + ts.end.bytes
            }
        case .cp(let configuration):
            out.appendU8(configuration.type); out += [0, 0, 0]
            for attribute in configuration.attributes {
                out.appendU16(attribute.type & 0x7FFF)
                out.appendU16(UInt16(attribute.value.count))
                out += attribute.value
            }
        case .encrypted(_, let body):
            out = body
        case .unknown(_, _, let body):
            out = body
        }
        return out
    }

    /// 一串载荷编码成链（每个带 4 字节通用头，next payload 指向下一个），返回字节与第一个载荷的类型。
    static func encodeChain(_ payloads: [IKEv2Payload]) -> (first: UInt8, bytes: [UInt8]) {
        var out: [UInt8] = []
        for (index, payload) in payloads.enumerated() {
            let next: UInt8
            if case .encrypted(let firstInner, _) = payload {
                // SK 载荷的 next payload 是里面第一个载荷的类型（RFC 7296 §3.14），它必须是最后一个。
                next = firstInner
            } else {
                next = index + 1 < payloads.count ? payloads[index + 1].type : 0
            }
            let body = payload.body
            out.appendU8(next)
            out.appendU8(0)
            out.appendU16(UInt16(4 + body.count))
            out += body
        }
        return (payloads.first?.type ?? 0, out)
    }

    // MARK: 解码

    /// 从 `first` 开始解析一串载荷。遇到 SK 载荷时把它原样留下（它总是最后一个）。
    static func decodeChain(first: UInt8, bytes: [UInt8]) throws -> [IKEv2Payload] {
        var reader = ByteReader(bytes)
        var type = first
        var payloads: [IKEv2Payload] = []
        while type != 0 {
            let next = try reader.u8()
            let critical = try reader.u8() & 0x80 != 0
            let length = Int(try reader.u16())
            guard length >= 4 else { throw IKEParseError.badLength }
            let body = try reader.take(length - 4)
            if type == IKEv2PayloadType.sk.rawValue {
                payloads.append(.encrypted(firstInner: next, body: body))
                break
            }
            payloads.append(try decode(type: type, critical: critical, body: body))
            type = next
        }
        return payloads
    }

    static func decode(type: UInt8, critical: Bool, body: [UInt8]) throws -> IKEv2Payload {
        var r = ByteReader(body)
        switch IKEv2PayloadType(rawValue: type) {
        case .sa:
            var proposals: [IKEv2Proposal] = []
            var more = true
            while more, !r.isAtEnd {
                more = try r.u8() == 2
                _ = try r.u8()
                let length = Int(try r.u16())
                guard length >= 8 else { throw IKEParseError.badLength }
                var p = ByteReader(try r.take(length - 4))
                let number = try p.u8(), protocolID = try p.u8()
                let spiSize = Int(try p.u8()), count = Int(try p.u8())
                let spi = try p.take(spiSize)
                var transforms: [IKEv2Transform] = []
                for _ in 0..<count {
                    _ = try p.u8(); _ = try p.u8()
                    let tLength = Int(try p.u16())
                    guard tLength >= 8 else { throw IKEParseError.badLength }
                    var t = ByteReader(try p.take(tLength - 4))
                    let kind = try t.u8()
                    _ = try t.u8()
                    let id = try t.u16()
                    var keyLength: UInt16?
                    while !t.isAtEnd {
                        let attributeType = try t.u16()
                        if attributeType & 0x8000 != 0 {
                            let value = try t.u16()
                            if attributeType & 0x7FFF == 14 { keyLength = value }
                        } else {
                            _ = try t.take(Int(try t.u16()))
                        }
                    }
                    guard let kind = IKEv2Transform.Kind(rawValue: kind) else { continue }
                    transforms.append(IKEv2Transform(kind, id, keyLength: keyLength))
                }
                proposals.append(IKEv2Proposal(number: number, protocolID: protocolID, spi: spi, transforms: transforms))
            }
            return .sa(proposals)
        case .ke:
            let group = try r.u16()
            _ = try r.u16()
            return .ke(group: group, data: r.rest())
        case .idi, .idr:
            let idType = try r.u8()
            _ = try r.take(3)
            let id = IKEv2Identification(type: idType, data: r.rest())
            return type == IKEv2PayloadType.idi.rawValue ? .idi(id) : .idr(id)
        case .cert:
            return .cert(encoding: try r.u8(), data: r.rest())
        case .certreq:
            return .certreq(encoding: try r.u8(), data: r.rest())
        case .auth:
            let method = try r.u8()
            _ = try r.take(3)
            return .auth(method: method, data: r.rest())
        case .nonce:
            return .nonce(body)
        case .notify:
            let protocolID = try r.u8(), spiSize = Int(try r.u8()), notifyType = try r.u16()
            let spi = try r.take(spiSize)
            return .notify(IKEv2Notify(protocolID: protocolID, spi: spi, type: notifyType, data: r.rest()))
        case .delete:
            let protocolID = try r.u8(), spiSize = Int(try r.u8()), count = Int(try r.u16())
            var spis: [[UInt8]] = []
            for _ in 0..<count { spis.append(try r.take(spiSize)) }
            return .delete(protocolID: protocolID, spis: spis)
        case .vendorID:
            return .vendorID(body)
        case .tsi, .tsr:
            let count = Int(try r.u8())
            _ = try r.take(3)
            var selectors: [TrafficSelector] = []
            for _ in 0..<count {
                let tsType = try r.u8(), ipProtocol = try r.u8(), length = Int(try r.u16())
                guard length >= 8 else { throw IKEParseError.badLength }
                var s = ByteReader(try r.take(length - 4))
                guard tsType == 7 else { continue } // 只认 IPv4 范围
                let startPort = try s.u16(), endPort = try s.u16()
                let start = IPv4Address(bytes: try s.take(4)), end = IPv4Address(bytes: try s.take(4))
                selectors.append(TrafficSelector(ipProtocol: ipProtocol, startPort: startPort, endPort: endPort,
                                                 start: start, end: end))
            }
            return type == IKEv2PayloadType.tsi.rawValue ? .tsi(selectors) : .tsr(selectors)
        case .cp:
            let cfgType = try r.u8()
            _ = try r.take(3)
            var attributes: [IKEv2Configuration.Pair] = []
            while !r.isAtEnd {
                let attributeType = try r.u16() & 0x7FFF
                let value = try r.take(Int(try r.u16()))
                attributes.append(.init(type: attributeType, value: value))
            }
            return .cp(IKEv2Configuration(type: cfgType, attributes: attributes))
        case .eap:
            return .eap(body)
        default:
            if critical { throw IKEParseError.unsupportedCriticalPayload(type) }
            return .unknown(type: type, critical: critical, body: body)
        }
    }
}

extension Array where Element == IKEv2Payload {
    func notifies(_ type: UInt16) -> [IKEv2Notify] {
        compactMap { if case .notify(let n) = $0, n.type == type { n } else { nil } }
    }
    var firstErrorNotify: IKEv2Notify? {
        lazy.compactMap { if case .notify(let n) = $0, n.isError { n } else { nil } }.first
    }
    var nonce: [UInt8]? { lazy.compactMap { if case .nonce(let n) = $0 { n } else { nil } }.first }
    var ke: (group: UInt16, data: [UInt8])? { lazy.compactMap { if case .ke(let g, let d) = $0 { (g, d) } else { nil } }.first }
    var sa: [IKEv2Proposal]? { lazy.compactMap { if case .sa(let p) = $0 { p } else { nil } }.first }
    var idr: IKEv2Identification? { lazy.compactMap { if case .idr(let i) = $0 { i } else { nil } }.first }
    var auth: (method: UInt8, data: [UInt8])? { lazy.compactMap { if case .auth(let m, let d) = $0 { (m, d) } else { nil } }.first }
    var cp: IKEv2Configuration? { lazy.compactMap { if case .cp(let c) = $0 { c } else { nil } }.first }
    var tsi: [TrafficSelector]? { lazy.compactMap { if case .tsi(let t) = $0 { t } else { nil } }.first }
    var tsr: [TrafficSelector]? { lazy.compactMap { if case .tsr(let t) = $0 { t } else { nil } }.first }
    var eap: [UInt8]? { lazy.compactMap { if case .eap(let e) = $0 { e } else { nil } }.first }
    var certificates: [(encoding: UInt8, data: [UInt8])] {
        compactMap { if case .cert(let e, let d) = $0 { (e, d) } else { nil } }
    }
}
