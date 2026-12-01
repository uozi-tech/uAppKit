import XCTest
@testable import UIPSecKit

/// 算法与密钥推导的已知答案。prf+ / SKEYSEED 的期望值是用 Python 标准库的 hmac 独立按 RFC 7296 算出来的。
final class IPSecCryptoTests: XCTestCase {
    private func hex(_ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            bytes.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return bytes
    }

    func testPRFPlusMatchesRFC7296() {
        let output = PRFAlgorithm.hmacSHA256.plus(key: Array(0..<32), seed: Array(100..<140), length: 80)
        XCTAssertEqual(output, hex("14804d6aae70b0a769babcc90c2869acf54e2b5ec018cc537b7130ddcdd3f843"
                                   + "eeb04c8a8cfc9a3f9935d2c8e4f4521fdbf38d9ceb03a13d295dc494663ac98615a66178ed5b8331098c93df08805232"))
    }

    func testIKESAKeyDerivation() {
        let suite = IKESuite(encryption: .aesGCM16(keyBits: 128), prf: .hmacSHA256, integrity: nil, dh: .ecp256)
        let keys = IKESAKeys.derive(suite: suite, sharedSecret: [UInt8](repeating: 3, count: 32),
                                    nonceI: [UInt8](repeating: 1, count: 16), nonceR: [UInt8](repeating: 2, count: 16),
                                    spiI: 0x1122_3344_5566_7788, spiR: 0x99AA_BBCC_DDEE_FF00)
        XCTAssertEqual(keys.skD, hex("0519f087eb6c8e768723d37bf23a0e3797c691772bb2a9cd810bdd082e4944ad"))
        XCTAssertEqual(keys.skEi, hex("68b7edbe7c50cc966c05594cd27b9dc80013ac7e"))
        XCTAssertEqual(keys.skEr, hex("f343fa4412963255f807d462cabb9e6900d6ec3d"))
        XCTAssertEqual(keys.skPi, hex("f700162da931fb0479afbe802f73c3f3a50f145c2cf3f00f107a4f410a2b794d"))
        XCTAssertEqual(keys.skPr, hex("b3c0e044aef943a0272af8ff63e93efd9a7ce27938725a258764dc8177f4ef58"))
        XCTAssertTrue(keys.skAi.isEmpty)
    }

    /// RFC 3602 §4 Case #2。
    func testAESCBCMatchesRFC3602() throws {
        let key = hex("c286696d887c9aa0611bbb3e2025a45a")
        let iv = hex("562e17996d093d28ddb3ba695a2e6f58")
        let plaintext = [UInt8](0..<32)
        let expected = hex("d296cd94c2cccf8a3a863028b5e1dc0a7586602d253cfff91b8266bea6d61ab1")
        let encrypted = try Cipher.cbcEncrypt(.aesCBC(keyBits: 128), key: key, iv: iv, plaintext: plaintext)
        XCTAssertEqual(encrypted, expected)
        XCTAssertEqual(try Cipher.cbcDecrypt(.aesCBC(keyBits: 128), key: key, iv: iv, ciphertext: expected), plaintext)
    }

    func testTripleDESRoundTrip() throws {
        let key = [UInt8](0..<24)
        let iv = [UInt8](repeating: 7, count: 8)
        let plaintext = [UInt8](0..<64)
        let encrypted = try Cipher.cbcEncrypt(.tripleDES, key: key, iv: iv, plaintext: plaintext)
        XCTAssertNotEqual(encrypted, plaintext)
        XCTAssertEqual(try Cipher.cbcDecrypt(.tripleDES, key: key, iv: iv, ciphertext: encrypted), plaintext)
    }

    func testGCMRejectsTamperedCiphertext() throws {
        let keyMaterial = [UInt8](0..<20)
        let iv = [UInt8](repeating: 9, count: 8)
        var sealed = try Cipher.gcmSeal(keyMaterial: keyMaterial, iv: iv, plaintext: Array("hello".utf8), aad: [1, 2])
        XCTAssertEqual(try Cipher.gcmOpen(keyMaterial: keyMaterial, iv: iv, ciphertextAndTag: sealed, aad: [1, 2]),
                       Array("hello".utf8))
        XCTAssertThrowsError(try Cipher.gcmOpen(keyMaterial: keyMaterial, iv: iv, ciphertextAndTag: sealed, aad: [1, 3]))
        sealed[0] ^= 1
        XCTAssertThrowsError(try Cipher.gcmOpen(keyMaterial: keyMaterial, iv: iv, ciphertextAndTag: sealed, aad: [1, 2]))
    }

    func testEveryDHGroupAgrees() throws {
        for group in DHGroup.allCases {
            let a = group.makeKeyPair()
            let b = group.makeKeyPair()
            XCTAssertEqual(a.publicValue.count, group.publicValueLength, "\(group)")
            XCTAssertEqual(try a.sharedSecret(peerPublicValue: b.publicValue),
                           try b.sharedSecret(peerPublicValue: a.publicValue), "\(group)")
        }
    }

    func testDHRejectsBadPublicValues() {
        for group in DHGroup.allCases {
            let pair = group.makeKeyPair()
            XCTAssertThrowsError(try pair.sharedSecret(peerPublicValue: [1, 2, 3]), "\(group) 长度不对")
        }
        // MODP：1 与 p-1 都是弱公钥（RFC 7296 §2.12 / SP 800-56A 的检查）。
        let modp = DHGroup.modp2048.makeKeyPair()
        var one = [UInt8](repeating: 0, count: 256)
        one[255] = 1
        XCTAssertThrowsError(try modp.sharedSecret(peerPublicValue: one))
    }

    /// PSK 的 AUTH：prf(prf(PSK, "Key Pad for IKEv2"), 签名内容)。
    func testPresharedKeyPad() {
        let pad = PRFAlgorithm.hmacSHA256(key: Array("secret".utf8), data: Array("Key Pad for IKEv2".utf8))
        XCTAssertEqual(PRFAlgorithm.hmacSHA256(key: pad, data: Array("msg".utf8)),
                       hex("78cb3e4a618ad84fae1317f2c968631564053ced275d78316ea3cabf66eac5eb"))
    }
}
