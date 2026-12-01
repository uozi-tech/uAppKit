import BigInt
import Crypto
import Foundation

/// Diffie-Hellman 组（Transform Type 4，IKEv1 叫 Group Description）。
public enum DHGroup: UInt16, Sendable, CaseIterable {
    /// 1024 位 MODP（RFC 2409 Group 2）：只给 IKEv1 的老设备。
    case modp1024 = 2
    /// 2048 位 MODP（RFC 3526 Group 14）。
    case modp2048 = 14
    /// NIST P-256（RFC 5903）。
    case ecp256 = 19
    /// NIST P-384。
    case ecp384 = 20
    /// Curve25519（RFC 8031）。
    case curve25519 = 31

    /// KE 载荷里公钥的字节长度。
    public var publicValueLength: Int {
        switch self {
        case .modp1024: 128
        case .modp2048: 256
        case .ecp256: 64
        case .ecp384: 96
        case .curve25519: 32
        }
    }

    public func makeKeyPair() -> DHKeyPair {
        switch self {
        case .modp1024, .modp2048: MODPKeyPair(group: self)
        case .ecp256: P256KeyPair()
        case .ecp384: P384KeyPair()
        case .curve25519: X25519KeyPair()
        }
    }
}

/// 一次 DH 交换的本端：公钥（KE 载荷的内容）和算共享密钥。
public protocol DHKeyPair: Sendable {
    var group: DHGroup { get }
    var publicValue: [UInt8] { get }
    /// 由对端的公钥算出 g^ir（按组规定的长度）。对端公钥不合法时抛 `IPSecCryptoError.invalidPublicValue`。
    func sharedSecret(peerPublicValue: [UInt8]) throws -> [UInt8]
}

struct P256KeyPair: DHKeyPair {
    let group = DHGroup.ecp256
    private let key = P256.KeyAgreement.PrivateKey()
    /// RFC 5903 §7：x ‖ y，不带 0x04 前缀，正是 rawRepresentation。
    var publicValue: [UInt8] { Array(key.publicKey.rawRepresentation) }

    func sharedSecret(peerPublicValue: [UInt8]) throws -> [UInt8] {
        guard let peer = try? P256.KeyAgreement.PublicKey(rawRepresentation: peerPublicValue),
              let secret = try? key.sharedSecretFromKeyAgreement(with: peer) else {
            throw IPSecCryptoError.invalidPublicValue
        }
        // 共享密钥是交点的 x 坐标（RFC 5903 §7），CryptoKit 给的就是它。
        return secret.withUnsafeBytes { Array($0) }
    }
}

struct P384KeyPair: DHKeyPair {
    let group = DHGroup.ecp384
    private let key = P384.KeyAgreement.PrivateKey()
    var publicValue: [UInt8] { Array(key.publicKey.rawRepresentation) }

    func sharedSecret(peerPublicValue: [UInt8]) throws -> [UInt8] {
        guard let peer = try? P384.KeyAgreement.PublicKey(rawRepresentation: peerPublicValue),
              let secret = try? key.sharedSecretFromKeyAgreement(with: peer) else {
            throw IPSecCryptoError.invalidPublicValue
        }
        return secret.withUnsafeBytes { Array($0) }
    }
}

struct X25519KeyPair: DHKeyPair {
    let group = DHGroup.curve25519
    private let key = Curve25519.KeyAgreement.PrivateKey()
    var publicValue: [UInt8] { Array(key.publicKey.rawRepresentation) }

    func sharedSecret(peerPublicValue: [UInt8]) throws -> [UInt8] {
        guard let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublicValue),
              let secret = try? key.sharedSecretFromKeyAgreement(with: peer) else {
            throw IPSecCryptoError.invalidPublicValue
        }
        let bytes = secret.withUnsafeBytes { Array($0) }
        // RFC 8031 §2.3：结果全零（对端给了小阶点）必须拒绝。
        guard bytes.contains(where: { $0 != 0 }) else { throw IPSecCryptoError.invalidPublicValue }
        return bytes
    }
}

struct MODPKeyPair: DHKeyPair {
    let group: DHGroup
    private let exponent: BigUInt
    let publicValue: [UInt8]

    init(group: DHGroup) {
        self.group = group
        let prime = MODPKeyPair.prime(group)
        // 指数取 2 × 安全强度的位数（2048 位组约 112 位强度 → 256 位够用，这里给 320 位留余量）。
        var exponent = BigUInt(Data(randomBytes(40)))
        if exponent < 2 { exponent += 2 }
        self.exponent = exponent
        publicValue = MODPKeyPair.pad(BigUInt(2).power(exponent, modulus: prime), to: group.publicValueLength)
    }

    func sharedSecret(peerPublicValue: [UInt8]) throws -> [UInt8] {
        let prime = MODPKeyPair.prime(group)
        let peer = BigUInt(Data(peerPublicValue))
        // 拒绝 0、1、p-1 和 ≥ p 的值（RFC 6989 的最小检查）。
        guard peerPublicValue.count == group.publicValueLength, peer > 1, peer < prime - 1 else {
            throw IPSecCryptoError.invalidPublicValue
        }
        return MODPKeyPair.pad(peer.power(exponent, modulus: prime), to: group.publicValueLength)
    }

    static func pad(_ value: BigUInt, to length: Int) -> [UInt8] {
        let bytes = Array(value.serialize())
        return [UInt8](repeating: 0, count: max(0, length - bytes.count)) + bytes
    }

    static func prime(_ group: DHGroup) -> BigUInt {
        switch group {
        case .modp1024: modp1024Prime
        default: modp2048Prime
        }
    }

    /// RFC 2409 §6.2。
    static let modp1024Prime = BigUInt("""
        FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD\
        EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED\
        EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381FFFFFFFFFFFFFFFF
        """, radix: 16)!

    /// RFC 3526 §3。
    static let modp2048Prime = BigUInt("""
        FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD\
        EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED\
        EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F\
        83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B\
        E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510\
        15728E5A8AACAA68FFFFFFFFFFFFFFFF
        """, radix: 16)!
}
