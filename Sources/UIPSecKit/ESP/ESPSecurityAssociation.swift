/// ESP 隧道模式的一对 SA（RFC 4303）：出方向把内层 IP 包加密封装，入方向核完整性、防重放、解密。
///
/// 报文：SPI(4) ‖ 序号(4) ‖ IV ‖ 密文[内层 IP 包 ‖ 填充 ‖ pad length ‖ next header(4 = IPv4)] ‖ ICV。
/// GCM（RFC 4106）：AAD = SPI ‖ 序号，ICV 是 16 字节 tag。CBC + HMAC：ICV 覆盖 SPI 到密文末尾。
/// 只在 lwIP 线程上用（不加锁）。
final class ESPSecurityAssociation {
    struct Direction {
        var spi: UInt32
        var encryptionKey: [UInt8]
        var integrityKey: [UInt8]
    }

    let encryption: EncryptionAlgorithm
    let integrity: IntegrityAlgorithm?
    /// 发出去用对端给的 SPI 与 i→r（我们是发起方）方向的密钥。
    let outbound: Direction
    /// 收进来认我们自己选的 SPI。
    let inbound: Direction
    private var nextSequence: UInt32 = 1
    private var replay = ReplayWindow()
    /// 收发的字节数（重协商、统计用）。
    private(set) var bytesOut = 0
    private(set) var bytesIn = 0
    /// 最后一次收到合法 ESP 包的时间（判断隧道是否还通）。
    private(set) var lastInbound: ContinuousClock.Instant?

    init(encryption: EncryptionAlgorithm, integrity: IntegrityAlgorithm?, outbound: Direction, inbound: Direction) {
        self.encryption = encryption
        self.integrity = integrity
        self.outbound = outbound
        self.inbound = inbound
    }

    /// 序号快用完了（2^32 - 1 之前要重协商；没开 ESN）。
    var isNearSequenceExhaustion: Bool { nextSequence > 0xF000_0000 }

    func encapsulate(_ packet: [UInt8]) throws -> [UInt8] {
        guard nextSequence != 0 else { throw ESPError.sequenceExhausted }
        let sequence = nextSequence
        nextSequence &+= 1
        var header: [UInt8] = []
        header.appendU32(outbound.spi)
        header.appendU32(sequence)
        let iv = randomBytes(encryption.ivLength)
        let block = encryption.isAEAD ? 4 : encryption.blockSize
        // 「pad length + next header」两字节之后对齐到块长（ESP 的密文至少 4 字节对齐）。
        let padLength = (block - (packet.count + 2) % block) % block
        var plaintext = packet
        plaintext.reserveCapacity(packet.count + padLength + 2)
        for i in 0..<padLength { plaintext.append(UInt8(i + 1)) } // RFC 4303 §2.4 的单调填充
        plaintext.append(UInt8(padLength))
        plaintext.append(4) // IPv4
        var out: [UInt8]
        if encryption.isAEAD {
            out = header + iv + (try Cipher.gcmSeal(keyMaterial: outbound.encryptionKey, iv: iv,
                                                     plaintext: plaintext, aad: header))
        } else {
            guard let integrity else { throw ESPError.malformed }
            out = header + iv + (try Cipher.cbcEncrypt(encryption, key: outbound.encryptionKey, iv: iv,
                                                         plaintext: plaintext))
            out += integrity.checksum(key: outbound.integrityKey, data: out)
        }
        bytesOut += packet.count
        return out
    }

    /// 解出内层 IP 包。重放、完整性不对、格式不对都抛错（调用方丢包即可，不影响 SA）。
    func decapsulate(_ packet: [UInt8]) throws -> [UInt8] {
        var r = ByteReader(packet)
        let spi = try r.u32()
        guard spi == inbound.spi else { throw ESPError.unknownSPI(spi) }
        let sequence = try r.u32()
        guard replay.check(sequence) else { throw ESPError.replay(sequence) }
        let ivLength = encryption.ivLength
        let plaintext: [UInt8]
        if encryption.isAEAD {
            guard packet.count >= 8 + ivLength + encryption.icvLength + 4 else { throw ESPError.malformed }
            let iv = Array(packet[8..<8 + ivLength])
            plaintext = try Cipher.gcmOpen(keyMaterial: inbound.encryptionKey, iv: iv,
                                           ciphertextAndTag: Array(packet[(8 + ivLength)...]),
                                           aad: Array(packet[0..<8]))
        } else {
            guard let integrity else { throw ESPError.malformed }
            let icv = integrity.outputLength
            guard packet.count >= 8 + ivLength + encryption.blockSize + icv else { throw ESPError.malformed }
            let expected = integrity.checksum(key: inbound.integrityKey, data: packet.prefix(packet.count - icv))
            guard constantTimeEqual(expected, Array(packet.suffix(icv))) else {
                throw IPSecCryptoError.authenticationFailed
            }
            let iv = Array(packet[8..<8 + ivLength])
            let ciphertext = Array(packet[(8 + ivLength)..<(packet.count - icv)])
            guard ciphertext.count % encryption.blockSize == 0 else { throw ESPError.malformed }
            plaintext = try Cipher.cbcDecrypt(encryption, key: inbound.encryptionKey, iv: iv, ciphertext: ciphertext)
        }
        // 完整性过了才记进防重放窗口（RFC 4303 §3.4.3）。
        replay.accept(sequence)
        guard plaintext.count >= 2 else { throw ESPError.malformed }
        let nextHeader = plaintext[plaintext.count - 1]
        let padLength = Int(plaintext[plaintext.count - 2])
        guard padLength + 2 <= plaintext.count else { throw ESPError.malformed }
        let inner = Array(plaintext.prefix(plaintext.count - padLength - 2))
        lastInbound = .now
        switch nextHeader {
        case 4:
            bytesIn += inner.count
            return inner
        case 59: // dummy packet（TFC），丢掉
            return []
        default:
            throw ESPError.unsupportedNextHeader(nextHeader)
        }
    }
}

/// 64 位防重放窗口（RFC 4303 §3.4.3 / RFC 6479 的简单版本）。
struct ReplayWindow {
    private(set) var highest: UInt32 = 0
    private var bitmap: UInt64 = 0

    func check(_ sequence: UInt32) -> Bool {
        guard sequence != 0 else { return false }
        if sequence > highest { return true }
        let offset = highest - sequence
        guard offset < 64 else { return false }
        return bitmap & (1 << offset) == 0
    }

    mutating func accept(_ sequence: UInt32) {
        if sequence > highest {
            let shift = sequence - highest
            bitmap = shift >= 64 ? 1 : (bitmap << shift) | 1
            highest = sequence
        } else {
            bitmap |= 1 << (highest - sequence)
        }
    }
}

enum ESPError: Error, Equatable {
    case unknownSPI(UInt32)
    case replay(UInt32)
    case malformed
    case sequenceExhausted
    case unsupportedNextHeader(UInt8)
}
