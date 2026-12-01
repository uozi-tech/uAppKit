import Crypto

/// ISAKMP / IKEv1 报文（RFC 2408、2409）。载荷原样留着字节：HASH 要按线上的样子算。
struct IKEv1Header: Equatable {
    static let aggressive: UInt8 = 4, main: UInt8 = 2, informational: UInt8 = 5, transaction: UInt8 = 6, quick: UInt8 = 32
    static let flagEncrypted: UInt8 = 0x01

    var initiatorCookie: UInt64
    var responderCookie: UInt64
    var exchange: UInt8
    var flags: UInt8
    var messageID: UInt32

    var isEncrypted: Bool { flags & Self.flagEncrypted != 0 }
}

enum IKEv1PayloadType {
    static let sa: UInt8 = 1, proposal: UInt8 = 2, transform: UInt8 = 3, ke: UInt8 = 4, id: UInt8 = 5
    static let cert: UInt8 = 6, certreq: UInt8 = 7, hash: UInt8 = 8, signature: UInt8 = 9, nonce: UInt8 = 10
    static let notification: UInt8 = 11, delete: UInt8 = 12, vendorID: UInt8 = 13, attribute: UInt8 = 14
    static let natD: UInt8 = 20, natOA: UInt8 = 21
}

/// 一个载荷：类型 + 正文（不含 4 字节的通用头）。
struct IKEv1Payload: Equatable {
    var type: UInt8
    var body: [UInt8]
}

enum IKEv1Message {
    /// 载荷链（每个带通用头，next payload 指向下一个）。
    static func encodeChain(_ payloads: [IKEv1Payload]) -> [UInt8] {
        var bytes: [UInt8] = []
        for (index, payload) in payloads.enumerated() {
            bytes.append(index + 1 < payloads.count ? payloads[index + 1].type : 0)
            bytes.append(0)
            bytes.appendU16(UInt16(4 + payload.body.count))
            bytes += payload.body
        }
        return bytes
    }

    static func header(_ header: IKEv1Header, firstPayload: UInt8, length: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.appendU64(header.initiatorCookie)
        bytes.appendU64(header.responderCookie)
        bytes.append(firstPayload)
        bytes.append(0x10) // 1.0
        bytes.append(header.exchange)
        bytes.append(header.flags)
        bytes.appendU32(header.messageID)
        bytes.appendU32(UInt32(length))
        return bytes
    }

    static func encode(_ header: IKEv1Header, payloads: [IKEv1Payload]) -> [UInt8] {
        let body = encodeChain(payloads)
        var plain = header
        plain.flags &= ~IKEv1Header.flagEncrypted
        return Self.header(plain, firstPayload: payloads.first?.type ?? 0, length: 28 + body.count) + body
    }

    /// 加密报文：正文 CBC 加密，补齐到块长（补的字节最后一个是补了多少减一，同 Linux 的实现）。返回报文与最后一个密文块（下一条的 IV）。
    static func encodeEncrypted(_ header: IKEv1Header, payloads: [IKEv1Payload], cipher: IKEv1Cipher,
                                iv: [UInt8]) throws -> (bytes: [UInt8], lastBlock: [UInt8]) {
        var body = encodeChain(payloads)
        let block = cipher.algorithm.blockSize
        let pad = block - body.count % block
        body += [UInt8](repeating: 0, count: pad - 1) + [UInt8(pad - 1)]
        let encrypted = try Cipher.cbcEncrypt(cipher.algorithm, key: cipher.key, iv: iv, plaintext: body)
        var flagged = header
        flagged.flags |= IKEv1Header.flagEncrypted
        let bytes = Self.header(flagged, firstPayload: payloads.first?.type ?? 0, length: 28 + encrypted.count) + encrypted
        return (bytes, Array(encrypted.suffix(block)))
    }

    struct Decoded {
        var header: IKEv1Header
        var payloads: [IKEv1Payload]
        /// 每个载荷在线上的完整字节（含通用头），按顺序。
        var raw: [[UInt8]]
        /// 加密报文的最后一个密文块（下一条的 IV）。
        var lastBlock: [UInt8]?

        /// HASH 之后的全部载荷（含通用头）：HASH(1/2) 就是对它算的。
        var afterHash: [UInt8] {
            guard let index = payloads.firstIndex(where: { $0.type == IKEv1PayloadType.hash }) else { return [] }
            return raw[(index + 1)...].flatMap { $0 }
        }

        func first(_ type: UInt8) -> [UInt8]? { payloads.first { $0.type == type }?.body }
        func all(_ type: UInt8) -> [[UInt8]] { payloads.filter { $0.type == type }.map(\.body) }
    }

    static func decodeHeader(_ bytes: [UInt8]) throws -> (IKEv1Header, firstPayload: UInt8) {
        var r = ByteReader(bytes)
        let icookie = try r.u64()
        let rcookie = try r.u64()
        let next = try r.u8()
        let version = try r.u8()
        guard version >> 4 == 1 else { throw IPSecError.malformed("不是 IKEv1") }
        let exchange = try r.u8()
        let flags = try r.u8()
        let messageID = try r.u32()
        let length = Int(try r.u32())
        guard length == bytes.count || (length <= bytes.count && length >= 28) else { throw IPSecError.malformed("长度") }
        return (IKEv1Header(initiatorCookie: icookie, responderCookie: rcookie, exchange: exchange, flags: flags,
                            messageID: messageID), next)
    }

    /// 解报文。加密的要给 `cipher` 与 `iv`。
    static func decode(_ bytes: [UInt8], cipher: IKEv1Cipher?, iv: [UInt8]?) throws -> Decoded {
        let (header, first) = try decodeHeader(bytes)
        var body = Array(bytes[28...])
        var lastBlock: [UInt8]?
        if header.isEncrypted {
            guard let cipher, let iv else { throw IPSecError.malformed("没有密钥解不开") }
            let block = cipher.algorithm.blockSize
            guard !body.isEmpty, body.count % block == 0 else { throw IPSecError.malformed("密文长度") }
            lastBlock = Array(body.suffix(block))
            body = try Cipher.cbcDecrypt(cipher.algorithm, key: cipher.key, iv: iv, ciphertext: body)
        }
        var payloads: [IKEv1Payload] = []
        var raw: [[UInt8]] = []
        var next = first
        var offset = 0
        while next != 0 {
            guard offset + 4 <= body.count else { throw IPSecError.malformed("载荷截断") }
            let length = Int(body.u16(at: offset + 2))
            guard length >= 4, offset + length <= body.count else { throw IPSecError.malformed("载荷长度") }
            payloads.append(IKEv1Payload(type: next, body: Array(body[(offset + 4)..<(offset + length)])))
            raw.append(Array(body[offset..<(offset + length)]))
            next = body[offset]
            offset += length
            guard payloads.count < 64 else { throw IPSecError.malformed("载荷太多") }
        }
        return Decoded(header: header, payloads: payloads, raw: raw, lastBlock: lastBlock)
    }
}

/// IKEv1 SA 的加密算法与密钥。
struct IKEv1Cipher {
    var algorithm: EncryptionAlgorithm
    var key: [UInt8]
}

/// 属性（RFC 2408 §3.3）：AF 位为 1 是两字节的定长值，否则是 TLV。
struct IKEv1Attribute: Equatable {
    var type: UInt16
    var value: [UInt8]

    static func short(_ type: UInt16, _ value: UInt16) -> IKEv1Attribute {
        var bytes: [UInt8] = []
        bytes.appendU16(value)
        return IKEv1Attribute(type: type | 0x8000, value: bytes)
    }

    static func long(_ type: UInt16, _ value: [UInt8]) -> IKEv1Attribute { IKEv1Attribute(type: type, value: value) }

    var baseType: UInt16 { type & 0x7FFF }
    var number: UInt32 { value.reduce(0) { $0 << 8 | UInt32($1) } }

    static func encode(_ attributes: [IKEv1Attribute]) -> [UInt8] {
        var bytes: [UInt8] = []
        for attribute in attributes {
            bytes.appendU16(attribute.type)
            if attribute.type & 0x8000 != 0 {
                bytes += attribute.value
            } else {
                bytes.appendU16(UInt16(attribute.value.count))
                bytes += attribute.value
            }
        }
        return bytes
    }

    static func decode(_ bytes: ArraySlice<UInt8>) throws -> [IKEv1Attribute] {
        var r = ByteReader(Array(bytes))
        var attributes: [IKEv1Attribute] = []
        while !r.isAtEnd {
            let type = try r.u16()
            if type & 0x8000 != 0 {
                attributes.append(IKEv1Attribute(type: type, value: try r.take(2)))
            } else {
                attributes.append(IKEv1Attribute(type: type, value: try r.take(Int(try r.u16()))))
            }
        }
        return attributes
    }
}

/// SA 载荷：DOI = IPsec，Situation = SIT_IDENTITY_ONLY，一个提议，若干变换。
struct IKEv1SA: Equatable {
    struct Transform: Equatable {
        var number: UInt8
        var id: UInt8
        var attributes: [IKEv1Attribute]

        func value(_ type: UInt16) -> UInt32? { attributes.first { $0.baseType == type }?.number }
    }

    static let protocolISAKMP: UInt8 = 1, protocolESP: UInt8 = 3

    var protocolID: UInt8
    var spi: [UInt8]
    var transforms: [Transform]

    var body: [UInt8] {
        var transformsBytes: [UInt8] = []
        for (index, transform) in transforms.enumerated() {
            let attributes = IKEv1Attribute.encode(transform.attributes)
            transformsBytes.append(index + 1 < transforms.count ? IKEv1PayloadType.transform : 0)
            transformsBytes.append(0)
            transformsBytes.appendU16(UInt16(8 + attributes.count))
            transformsBytes += [transform.number, transform.id, 0, 0] + attributes
        }
        var proposal: [UInt8] = [0, 0]
        proposal.appendU16(UInt16(8 + spi.count + transformsBytes.count))
        proposal += [1, protocolID, UInt8(spi.count), UInt8(transforms.count)] + spi + transformsBytes
        var bytes: [UInt8] = []
        bytes.appendU32(1) // DOI IPsec
        bytes.appendU32(1) // SIT_IDENTITY_ONLY
        return bytes + proposal
    }

    init(protocolID: UInt8, spi: [UInt8], transforms: [Transform]) {
        self.protocolID = protocolID
        self.spi = spi
        self.transforms = transforms
    }

    /// 解第一个提议。
    init(body: [UInt8]) throws {
        var r = ByteReader(body)
        _ = try r.u32()
        _ = try r.u32()
        _ = try r.u8()
        _ = try r.u8()
        _ = try r.u16()
        _ = try r.u8()
        protocolID = try r.u8()
        let spiSize = Int(try r.u8())
        let count = Int(try r.u8())
        spi = try r.take(spiSize)
        transforms = []
        for _ in 0..<count {
            _ = try r.u8()
            _ = try r.u8()
            let length = Int(try r.u16())
            guard length >= 8 else { throw IPSecError.malformed("变换长度") }
            let number = try r.u8()
            let id = try r.u8()
            _ = try r.u16()
            let attributes = try IKEv1Attribute.decode(ArraySlice(try r.take(length - 8)))
            transforms.append(Transform(number: number, id: id, attributes: attributes))
        }
    }
}

/// 第一阶段算出来的东西（RFC 2409 §5）。
struct IKEv1Phase1Keys {
    var hash: IKEv1Hash
    var skeyid: [UInt8]
    var skeyidD: [UInt8]
    var skeyidA: [UInt8]
    var cipher: IKEv1Cipher

    /// 预共享密钥：SKEYID = prf(PSK, Ni_b | Nr_b)。
    static func derive(hash: IKEv1Hash, encryption: EncryptionAlgorithm, psk: [UInt8], sharedSecret: [UInt8],
                       nonceI: [UInt8], nonceR: [UInt8], cookieI: UInt64, cookieR: UInt64) -> IKEv1Phase1Keys {
        var cookies: [UInt8] = []
        cookies.appendU64(cookieI)
        cookies.appendU64(cookieR)
        let skeyid = hash.prf(key: psk, data: nonceI + nonceR)
        let d = hash.prf(key: skeyid, data: sharedSecret + cookies + [0])
        let a = hash.prf(key: skeyid, data: d + sharedSecret + cookies + [1])
        let e = hash.prf(key: skeyid, data: a + sharedSecret + cookies + [2])
        // SKEYID_e 不够长就按附录 B 扩：K1 = prf(SKEYID_e, 0)，Kn = prf(SKEYID_e, Kn-1)。
        let keyLength = encryption.keyMaterialLength
        var key = e
        if key.count < keyLength {
            var material: [UInt8] = []
            var block = hash.prf(key: e, data: [0])
            while material.count < keyLength {
                material += block
                block = hash.prf(key: e, data: block)
            }
            key = material
        }
        return IKEv1Phase1Keys(hash: hash, skeyid: skeyid, skeyidD: d, skeyidA: a,
                               cipher: IKEv1Cipher(algorithm: encryption, key: Array(key.prefix(keyLength))))
    }

    /// 第二阶段的 KEYMAT = prf(SKEYID_d, [g^xy] | protocol | SPI | Ni_b | Nr_b) 一路续下去（§5.5）。
    func keymat(sharedSecret: [UInt8]?, protocolID: UInt8, spi: UInt32, nonceI: [UInt8], nonceR: [UInt8],
                length: Int) -> [UInt8] {
        var seed = (sharedSecret ?? []) + [protocolID]
        seed.appendU32(spi)
        seed += nonceI + nonceR
        var material: [UInt8] = []
        var previous: [UInt8] = []
        while material.count < length {
            previous = hash.prf(key: skeyidD, data: previous + seed)
            material += previous
        }
        return Array(material.prefix(length))
    }
}

/// IKEv1 协商出来的散列（prf 用它的 HMAC）。
enum IKEv1Hash: UInt16 {
    case md5 = 1, sha1 = 2, sha256 = 4, sha384 = 5, sha512 = 6

    func digest(_ data: [UInt8]) -> [UInt8] {
        switch self {
        case .md5: Array(Insecure.MD5.hash(data: data))
        case .sha1: Array(Insecure.SHA1.hash(data: data))
        case .sha256: Array(SHA256.hash(data: data))
        case .sha384: Array(SHA384.hash(data: data))
        case .sha512: Array(SHA512.hash(data: data))
        }
    }

    func prf(key: [UInt8], data: [UInt8]) -> [UInt8] {
        let key = SymmetricKey(data: key)
        switch self {
        case .md5: return Array(HMAC<Insecure.MD5>.authenticationCode(for: data, using: key))
        case .sha1: return Array(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: key))
        case .sha256: return Array(HMAC<SHA256>.authenticationCode(for: data, using: key))
        case .sha384: return Array(HMAC<SHA384>.authenticationCode(for: data, using: key))
        case .sha512: return Array(HMAC<SHA512>.authenticationCode(for: data, using: key))
        }
    }
}
