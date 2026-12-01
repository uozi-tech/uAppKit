/// IKEv2 报文：28 字节头 + 载荷链（RFC 7296 §3.1），以及 SK 加密载荷的加解密（§3.14、RFC 5282）。

public struct IKEv2Header: Hashable, Sendable {
    public static let length = 28
    public static let flagInitiator: UInt8 = 0x08
    public static let flagResponse: UInt8 = 0x20

    public var initiatorSPI: UInt64
    public var responderSPI: UInt64
    public var exchange: IKEv2ExchangeType
    public var flags: UInt8
    public var messageID: UInt32

    public var isResponse: Bool { flags & Self.flagResponse != 0 }
    public var fromInitiator: Bool { flags & Self.flagInitiator != 0 }

    func encode(nextPayload: UInt8, totalLength: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.appendU64(initiatorSPI)
        out.appendU64(responderSPI)
        out.appendU8(nextPayload)
        out.appendU8(0x20) // 2.0
        out.appendU8(exchange.rawValue)
        out.appendU8(flags)
        out.appendU32(messageID)
        out.appendU32(UInt32(totalLength))
        return out
    }
}

/// 一个方向的 SK 密钥。
struct IKEv2SKKeys: Sendable {
    var encryption: EncryptionAlgorithm
    var encryptionKey: [UInt8]
    var integrity: IntegrityAlgorithm?
    var integrityKey: [UInt8]
}

enum IKEv2Message {
    /// 明文报文（IKE_SA_INIT）。
    static func encode(header: IKEv2Header, payloads: [IKEv2Payload]) -> [UInt8] {
        let chain = IKEv2Payload.encodeChain(payloads)
        return header.encode(nextPayload: chain.first, totalLength: IKEv2Header.length + chain.bytes.count) + chain.bytes
    }

    /// 加密报文：所有载荷装进一个 SK 载荷。
    static func encodeEncrypted(header: IKEv2Header, payloads: [IKEv2Payload], keys: IKEv2SKKeys) throws -> [UInt8] {
        let inner = IKEv2Payload.encodeChain(payloads)
        let algorithm = keys.encryption
        let iv = randomBytes(algorithm.ivLength)
        // 填充到块长（AEAD 不需要对齐，只带 1 字节 pad length = 0）。
        let block = algorithm.isAEAD ? 1 : algorithm.blockSize
        let padLength = (block - (inner.bytes.count + 1) % block) % block
        let plaintext = inner.bytes + [UInt8](repeating: 0, count: padLength) + [UInt8(padLength)]
        let icvLength = algorithm.isAEAD ? algorithm.icvLength : (keys.integrity?.outputLength ?? 0)
        let cipherLength = plaintext.count + (algorithm.isAEAD ? algorithm.icvLength : 0)
        let skBodyLength = iv.count + cipherLength + (algorithm.isAEAD ? 0 : icvLength)
        let total = IKEv2Header.length + 4 + skBodyLength
        var message = header.encode(nextPayload: IKEv2PayloadType.sk.rawValue, totalLength: total)
        message.appendU8(inner.first)
        message.appendU8(0)
        message.appendU16(UInt16(4 + skBodyLength))
        if algorithm.isAEAD {
            let aad = message
            let sealed = try Cipher.gcmSeal(keyMaterial: keys.encryptionKey, iv: iv, plaintext: plaintext, aad: aad)
            message += iv + sealed
        } else {
            guard let integrity = keys.integrity else { throw IPSecCryptoError.wrongMode }
            message += iv + (try Cipher.cbcEncrypt(algorithm, key: keys.encryptionKey, iv: iv, plaintext: plaintext))
            message += integrity.checksum(key: keys.integrityKey, data: message)
        }
        return message
    }

    /// 解出头与载荷（加密载荷原样留着）。
    static func decode(_ bytes: [UInt8]) throws -> (header: IKEv2Header, payloads: [IKEv2Payload]) {
        var r = ByteReader(bytes)
        let spiI = try r.u64(), spiR = try r.u64()
        let next = try r.u8(), version = try r.u8(), exchange = try r.u8(), flags = try r.u8()
        let messageID = try r.u32(), length = Int(try r.u32())
        guard version >> 4 == 2 else { throw IKEParseError.unsupportedVersion(version) }
        guard length == bytes.count else { throw IKEParseError.badLength }
        guard let exchangeType = IKEv2ExchangeType(rawValue: exchange) else {
            throw IKEParseError.malformed("exchange \(exchange)")
        }
        let header = IKEv2Header(initiatorSPI: spiI, responderSPI: spiR, exchange: exchangeType,
                                 flags: flags, messageID: messageID)
        return (header, try IKEv2Payload.decodeChain(first: next, bytes: r.rest()))
    }

    /// 解开报文里的 SK 载荷：先核完整性（或 GCM tag），再解密、去填充、解析内层载荷。
    /// 没有 SK 载荷时返回 nil。
    static func decrypt(_ bytes: [UInt8], keys: IKEv2SKKeys) throws -> [IKEv2Payload]? {
        let decoded = try decode(bytes)
        guard case .encrypted(let firstInner, let body)? = decoded.payloads.last else { return nil }
        let algorithm = keys.encryption
        let skStart = bytes.count - body.count // SK 主体在整个报文里的起点
        let plaintext: [UInt8]
        if algorithm.isAEAD {
            guard body.count >= algorithm.ivLength + algorithm.icvLength + 1 else { throw IKEParseError.truncated }
            let iv = Array(body.prefix(algorithm.ivLength))
            let aad = Array(bytes.prefix(skStart))
            plaintext = try Cipher.gcmOpen(keyMaterial: keys.encryptionKey, iv: iv,
                                           ciphertextAndTag: Array(body.dropFirst(algorithm.ivLength)), aad: aad)
        } else {
            guard let integrity = keys.integrity else { throw IPSecCryptoError.wrongMode }
            let icvLength = integrity.outputLength
            guard body.count >= algorithm.ivLength + icvLength + algorithm.blockSize else { throw IKEParseError.truncated }
            let expected = integrity.checksum(key: keys.integrityKey, data: bytes.prefix(bytes.count - icvLength))
            guard constantTimeEqual(expected, Array(bytes.suffix(icvLength))) else {
                throw IPSecCryptoError.authenticationFailed
            }
            let iv = Array(body.prefix(algorithm.ivLength))
            let ciphertext = Array(body.dropFirst(algorithm.ivLength).dropLast(icvLength))
            guard ciphertext.count % algorithm.blockSize == 0 else { throw IKEParseError.badLength }
            plaintext = try Cipher.cbcDecrypt(algorithm, key: keys.encryptionKey, iv: iv, ciphertext: ciphertext)
        }
        guard let padLength = plaintext.last.map(Int.init), padLength + 1 <= plaintext.count else {
            throw IKEParseError.badLength
        }
        let inner = Array(plaintext.dropLast(padLength + 1))
        return decoded.payloads.dropLast() + (try IKEv2Payload.decodeChain(first: firstInner, bytes: inner))
    }
}

func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var difference: UInt8 = 0
    for i in 0..<a.count { difference |= a[i] ^ b[i] }
    return difference == 0
}
