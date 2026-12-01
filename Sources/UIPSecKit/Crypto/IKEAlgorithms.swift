import _CryptoExtras
import Crypto
import Foundation

/// IKE / ESP 用到的算法与它们在 IANA 表里的编号（RFC 7296 §3.3.2、IKEv2 Transform Type 值）。
/// 只实现协商里会出现的那几个；新加的算法在这里加一个 case，编号、长度、运算放在同一处。

/// 伪随机函数（Transform Type 2）。
public enum PRFAlgorithm: UInt16, Sendable, CaseIterable {
    case hmacSHA1 = 2
    case hmacSHA256 = 5
    case hmacSHA384 = 6
    case hmacSHA512 = 7

    /// 输出长度，也是 SK_d / SK_pi / SK_pr 的长度（RFC 7296 §2.13：prf 的「首选密钥长度」）。
    public var outputLength: Int {
        switch self {
        case .hmacSHA1: 20
        case .hmacSHA256: 32
        case .hmacSHA384: 48
        case .hmacSHA512: 64
        }
    }

    public func callAsFunction(key: some DataProtocol, data: some DataProtocol) -> [UInt8] {
        let key = SymmetricKey(data: Array(key))
        switch self {
        case .hmacSHA1: return Array(HMAC<Insecure.SHA1>.authenticationCode(for: Array(data), using: key))
        case .hmacSHA256: return Array(HMAC<SHA256>.authenticationCode(for: Array(data), using: key))
        case .hmacSHA384: return Array(HMAC<SHA384>.authenticationCode(for: Array(data), using: key))
        case .hmacSHA512: return Array(HMAC<SHA512>.authenticationCode(for: Array(data), using: key))
        }
    }

    /// prf+（RFC 7296 §2.13）：T1 = prf(K, S | 0x01)，T2 = prf(K, T1 | S | 0x02) …，取前 `length` 字节。
    public func plus(key: [UInt8], seed: [UInt8], length: Int) -> [UInt8] {
        precondition(length <= 255 * outputLength, "prf+ 最多 255 轮")
        var output: [UInt8] = []
        output.reserveCapacity(length + outputLength)
        var previous: [UInt8] = []
        var counter: UInt8 = 1
        while output.count < length {
            previous = self(key: key, data: previous + seed + [counter])
            output += previous
            counter &+= 1
        }
        return Array(output.prefix(length))
    }
}

/// 完整性校验（Transform Type 3）：HMAC 截断。
public enum IntegrityAlgorithm: UInt16, Sendable, CaseIterable {
    case hmacSHA1_96 = 2
    case hmacSHA256_128 = 12
    case hmacSHA384_192 = 13
    case hmacSHA512_256 = 14

    public var keyLength: Int {
        switch self {
        case .hmacSHA1_96: 20
        case .hmacSHA256_128: 32
        case .hmacSHA384_192: 48
        case .hmacSHA512_256: 64
        }
    }

    public var outputLength: Int {
        switch self {
        case .hmacSHA1_96: 12
        case .hmacSHA256_128: 16
        case .hmacSHA384_192: 24
        case .hmacSHA512_256: 32
        }
    }

    var prf: PRFAlgorithm {
        switch self {
        case .hmacSHA1_96: .hmacSHA1
        case .hmacSHA256_128: .hmacSHA256
        case .hmacSHA384_192: .hmacSHA384
        case .hmacSHA512_256: .hmacSHA512
        }
    }

    public func checksum(key: [UInt8], data: some DataProtocol) -> [UInt8] {
        Array(prf(key: key, data: data).prefix(outputLength))
    }
}

/// 加密（Transform Type 1）。密钥长度另由 Key Length 属性给（位）。
public enum EncryptionAlgorithm: Hashable, Sendable {
    /// ENCR_AES_CBC（12）。
    case aesCBC(keyBits: Int)
    /// ENCR_AES_GCM_16（20）：16 字节 ICV，密钥材料末尾另带 4 字节 salt（RFC 4106 / RFC 5282）。
    case aesGCM16(keyBits: Int)
    /// ENCR_3DES（3），只给 IKEv1 的老设备用。
    case tripleDES

    public var transformID: UInt16 {
        switch self {
        case .aesCBC: 12
        case .aesGCM16: 20
        case .tripleDES: 3
        }
    }

    public var keyBits: Int? {
        switch self {
        case .aesCBC(let bits), .aesGCM16(let bits): bits
        case .tripleDES: nil
        }
    }

    public var isAEAD: Bool { if case .aesGCM16 = self { true } else { false } }

    /// 从 prf+ 取的密钥材料长度（AEAD 多 4 字节 salt）。
    public var keyMaterialLength: Int {
        switch self {
        case .aesCBC(let bits): bits / 8
        case .aesGCM16(let bits): bits / 8 + 4
        case .tripleDES: 24
        }
    }

    /// 报文里显式带的 IV 长度。
    public var ivLength: Int {
        switch self {
        case .aesCBC: 16
        case .aesGCM16: 8
        case .tripleDES: 8
        }
    }

    public var blockSize: Int {
        switch self {
        case .aesCBC: 16
        case .aesGCM16: 4
        case .tripleDES: 8
        }
    }

    /// AEAD 的 ICV 长度；非 AEAD 为 0（完整性另由 IntegrityAlgorithm 管）。
    public var icvLength: Int { isAEAD ? 16 : 0 }

    /// 由编号与 Key Length 属性还原；不认识的返回 nil。
    public init?(transformID: UInt16, keyBits: Int?) {
        switch (transformID, keyBits) {
        case (12, let bits?) where [128, 192, 256].contains(bits): self = .aesCBC(keyBits: bits)
        case (20, let bits?) where [128, 192, 256].contains(bits): self = .aesGCM16(keyBits: bits)
        case (3, nil): self = .tripleDES
        default: return nil
        }
    }
}

/// 对称加解密的一次调用（CBC 不带填充：IKE / ESP 自己填）。
enum Cipher {
    static func cbcEncrypt(_ algorithm: EncryptionAlgorithm, key: [UInt8], iv: [UInt8], plaintext: [UInt8]) throws -> [UInt8] {
        switch algorithm {
        case .aesCBC:
            return Array(try AES._CBC.encrypt(plaintext, using: SymmetricKey(data: key),
                                              iv: try AES._CBC.IV(ivBytes: iv), noPadding: true))
        case .tripleDES:
            return try TripleDES.crypt(encrypt: true, key: key, iv: iv, data: plaintext)
        case .aesGCM16:
            throw IPSecCryptoError.wrongMode
        }
    }

    static func cbcDecrypt(_ algorithm: EncryptionAlgorithm, key: [UInt8], iv: [UInt8], ciphertext: [UInt8]) throws -> [UInt8] {
        switch algorithm {
        case .aesCBC:
            return Array(try AES._CBC.decrypt(ciphertext, using: SymmetricKey(data: key),
                                              iv: try AES._CBC.IV(ivBytes: iv), noPadding: true))
        case .tripleDES:
            return try TripleDES.crypt(encrypt: false, key: key, iv: iv, data: ciphertext)
        case .aesGCM16:
            throw IPSecCryptoError.wrongMode
        }
    }

    /// AES-GCM：nonce = salt(4) ‖ iv(8)（RFC 4106 §4）。返回密文 ‖ 16 字节 tag。
    static func gcmSeal(keyMaterial: [UInt8], iv: [UInt8], plaintext: [UInt8], aad: [UInt8]) throws -> [UInt8] {
        let key = SymmetricKey(data: keyMaterial.dropLast(4))
        let nonce = try AES.GCM.Nonce(data: keyMaterial.suffix(4) + iv)
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
        return Array(sealed.ciphertext) + Array(sealed.tag)
    }

    static func gcmOpen(keyMaterial: [UInt8], iv: [UInt8], ciphertextAndTag: [UInt8], aad: [UInt8]) throws -> [UInt8] {
        guard ciphertextAndTag.count >= 16 else { throw IPSecCryptoError.truncated }
        let key = SymmetricKey(data: keyMaterial.dropLast(4))
        let nonce = try AES.GCM.Nonce(data: keyMaterial.suffix(4) + iv)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertextAndTag.dropLast(16),
                                        tag: ciphertextAndTag.suffix(16))
        do {
            return Array(try AES.GCM.open(box, using: key, authenticating: aad))
        } catch {
            throw IPSecCryptoError.authenticationFailed
        }
    }
}

public enum IPSecCryptoError: Error, Sendable, Equatable {
    case wrongMode
    case truncated
    /// ICV / GCM tag 对不上（被篡改，或密钥不对）。
    case authenticationFailed
    case invalidPublicValue
    case unsupportedGroup(UInt16)
    case commonCrypto(Int32)
}

/// 随机字节（SecRandom / arc4random 背后都是系统的 CSPRNG）。
func randomBytes(_ count: Int) -> [UInt8] {
    var generator = SystemRandomNumberGenerator()
    return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
}
