import CommonCrypto
import Crypto

/// MS-CHAPv2 的计算（RFC 2759）与它导出的 MPPE 密钥（RFC 3079）。只做客户端（peer）这一侧。
enum MSCHAPv2 {
    /// ChallengeHash = SHA1(PeerChallenge | AuthenticatorChallenge | UserName) 的前 8 字节。
    static func challengeHash(peerChallenge: [UInt8], authenticatorChallenge: [UInt8], username: String) -> [UInt8] {
        Array(Insecure.SHA1.hash(data: peerChallenge + authenticatorChallenge + Array(username.utf8)).prefix(8))
    }

    /// NtPasswordHash = MD4(UTF-16LE(password))。
    static func passwordHash(_ password: String) -> [UInt8] {
        MD4.hash(password.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
    }

    /// NT-Response：密码散列补零到 21 字节，切三段 7 字节各当一把 DES 钥匙加密 ChallengeHash。
    static func ntResponse(challengeHash: [UInt8], passwordHash: [UInt8]) throws -> [UInt8] {
        let padded = passwordHash + [UInt8](repeating: 0, count: 21 - passwordHash.count)
        var response: [UInt8] = []
        for part in 0..<3 {
            response += try desEncrypt(key7: Array(padded[part * 7..<part * 7 + 7]), block: challengeHash)
        }
        return response
    }

    /// 服务器的 Authenticator Response（"S=" + 40 个大写十六进制）。
    static func authenticatorResponse(passwordHash: [UInt8], ntResponse: [UInt8], challengeHash: [UInt8]) -> String {
        let magic1 = Array("Magic server to client signing constant".utf8)
        let magic2 = Array("Pad to make it do more than one iteration".utf8)
        let passwordHashHash = MD4.hash(passwordHash)
        let first = Array(Insecure.SHA1.hash(data: passwordHashHash + ntResponse + magic1))
        let digest = Insecure.SHA1.hash(data: first + challengeHash + magic2)
        return "S=" + digest.map { String(format: "%02X", $0) }.joined()
    }

    /// EAP-MSCHAPv2 导出给 IKEv2 的 MSK：MasterReceiveKey | MasterSendKey（按服务器的说法命名，两端算出来一样）。
    static func msk(passwordHash: [UInt8], ntResponse: [UInt8]) -> [UInt8] {
        let master = masterKey(passwordHash: passwordHash, ntResponse: ntResponse)
        // RFC 3079 §3.4 的 Magic2（客户端的发送 = 服务器的接收）与 Magic3（客户端的接收 = 服务器的发送）。
        return asymmetricStartKey(master: master, magic: magic2) + asymmetricStartKey(master: master, magic: magic3)
    }

    static func masterKey(passwordHash: [UInt8], ntResponse: [UInt8]) -> [UInt8] {
        let magic = Array("This is the MPPE Master Key".utf8)
        return Array(Insecure.SHA1.hash(data: MD4.hash(passwordHash) + ntResponse + magic).prefix(16))
    }

    static func asymmetricStartKey(master: [UInt8], magic: [UInt8]) -> [UInt8] {
        let pad1 = [UInt8](repeating: 0, count: 40)
        let pad2 = [UInt8](repeating: 0xF2, count: 40)
        return Array(Insecure.SHA1.hash(data: master + pad1 + magic + pad2).prefix(16))
    }

    static let magic2 = Array(("On the client side, this is the send key; "
                               + "on the server side, it is the receive key.").utf8)
    static let magic3 = Array(("On the client side, this is the receive key; "
                               + "on the server side, it is the send key.").utf8)

    /// 7 字节扩成带奇偶位的 8 字节 DES 钥匙，ECB 加密一个块。
    private static func desEncrypt(key7: [UInt8], block: [UInt8]) throws -> [UInt8] {
        var key = [UInt8](repeating: 0, count: 8)
        key[0] = key7[0]
        key[1] = (key7[0] << 7) | (key7[1] >> 1)
        key[2] = (key7[1] << 6) | (key7[2] >> 2)
        key[3] = (key7[2] << 5) | (key7[3] >> 3)
        key[4] = (key7[3] << 4) | (key7[4] >> 4)
        key[5] = (key7[4] << 3) | (key7[5] >> 5)
        key[6] = (key7[5] << 2) | (key7[6] >> 6)
        key[7] = key7[6] << 1
        for index in 0..<8 {
            let byte = key[index] & 0xFE
            key[index] = byte | (byte.nonzeroBitCount % 2 == 0 ? 1 : 0)
        }
        var out = [UInt8](repeating: 0, count: 8)
        var moved = 0
        let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode),
                             key, 8, nil, block, 8, &out, 8, &moved)
        guard status == kCCSuccess else { throw IPSecCryptoError.commonCrypto(status) }
        return out
    }
}

/// MD4（RFC 1320）。只给 MS-CHAPv2 用；CommonCrypto 的 CC_MD4 已弃用。
enum MD4 {
    static func hash(_ message: [UInt8]) -> [UInt8] {
        var a: UInt32 = 0x6745_2301, b: UInt32 = 0xEFCD_AB89, c: UInt32 = 0x98BA_DCFE, d: UInt32 = 0x1032_5476
        var data = message
        let bitLength = UInt64(message.count) * 8
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        for shift in stride(from: 0, to: 64, by: 8) { data.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift))) }

        func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }
        for chunk in stride(from: 0, to: data.count, by: 64) {
            var x = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 {
                let o = chunk + i * 4
                x[i] = UInt32(data[o]) | UInt32(data[o + 1]) << 8 | UInt32(data[o + 2]) << 16 | UInt32(data[o + 3]) << 24
            }
            let (aa, bb, cc, dd) = (a, b, c, d)
            func f(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (~x & z) }
            func g(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (x & z) | (y & z) }
            func h(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { x ^ y ^ z }
            for i in [0, 4, 8, 12] {
                a = rotl(a &+ f(b, c, d) &+ x[i], 3)
                d = rotl(d &+ f(a, b, c) &+ x[i + 1], 7)
                c = rotl(c &+ f(d, a, b) &+ x[i + 2], 11)
                b = rotl(b &+ f(c, d, a) &+ x[i + 3], 19)
            }
            for i in 0..<4 {
                a = rotl(a &+ g(b, c, d) &+ x[i] &+ 0x5A82_7999, 3)
                d = rotl(d &+ g(a, b, c) &+ x[i + 4] &+ 0x5A82_7999, 5)
                c = rotl(c &+ g(d, a, b) &+ x[i + 8] &+ 0x5A82_7999, 9)
                b = rotl(b &+ g(c, d, a) &+ x[i + 12] &+ 0x5A82_7999, 13)
            }
            for i in [0, 2, 1, 3] {
                a = rotl(a &+ h(b, c, d) &+ x[i] &+ 0x6ED9_EBA1, 3)
                d = rotl(d &+ h(a, b, c) &+ x[i + 8] &+ 0x6ED9_EBA1, 9)
                c = rotl(c &+ h(d, a, b) &+ x[i + 4] &+ 0x6ED9_EBA1, 11)
                b = rotl(b &+ h(c, d, a) &+ x[i + 12] &+ 0x6ED9_EBA1, 15)
            }
            a = a &+ aa; b = b &+ bb; c = c &+ cc; d = d &+ dd
        }
        return [a, b, c, d].flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }
    }
}
