import XCTest
@testable import UIPSecKit

final class IKEv1MessageTests: XCTestCase {
    private let header = IKEv1Header(initiatorCookie: 0x0102_0304_0506_0708, responderCookie: 0x1112_1314_1516_1718,
                                     exchange: IKEv1Header.quick, flags: 0, messageID: 0xCAFE_BABE)

    private var payloads: [IKEv1Payload] {
        let sa = IKEv1SA(protocolID: IKEv1SA.protocolESP, spi: [1, 2, 3, 4], transforms: [
            .init(number: 1, id: 12, attributes: [.short(1, 1), .long(2, [0, 0, 0x0E, 0x10]), .short(4, 3), .short(5, 5),
                                                  .short(6, 256)]),
            .init(number: 2, id: 3, attributes: [.short(5, 2)]),
        ])
        return [IKEv1Payload(type: IKEv1PayloadType.hash, body: [UInt8](repeating: 7, count: 20)),
                IKEv1Payload(type: IKEv1PayloadType.sa, body: sa.body),
                IKEv1Payload(type: IKEv1PayloadType.nonce, body: [UInt8](repeating: 9, count: 32))]
    }

    func testSAPayloadRoundTrip() throws {
        let sa = try IKEv1SA(body: payloads[1].body)
        XCTAssertEqual(sa.spi, [1, 2, 3, 4])
        XCTAssertEqual(sa.transforms.count, 2)
        XCTAssertEqual(sa.transforms[0].value(2), 3600)
        XCTAssertEqual(sa.transforms[0].value(6), 256)
        XCTAssertEqual(sa.transforms[1].id, 3)
    }

    func testEncryptedRoundTripKeepsHashedBytes() throws {
        for algorithm in [EncryptionAlgorithm.aesCBC(keyBits: 256), .tripleDES] {
            let cipher = IKEv1Cipher(algorithm: algorithm, key: randomBytes(algorithm.keyMaterialLength))
            let iv = randomBytes(algorithm.blockSize)
            let (bytes, lastBlock) = try IKEv1Message.encodeEncrypted(header, payloads: payloads, cipher: cipher, iv: iv)
            let decoded = try IKEv1Message.decode(bytes, cipher: cipher, iv: iv)
            XCTAssertEqual(decoded.payloads, payloads)
            XCTAssertEqual(decoded.lastBlock, lastBlock)
            // HASH 之后的字节和发送方算 HASH 时用的一模一样（补齐的字节不算进去）。
            XCTAssertEqual(decoded.afterHash, IKEv1Message.encodeChain(Array(payloads.dropFirst())))
        }
    }

    func testPhase1KeyExpansion() {
        // 3DES 要 24 字节，SHA-1 的 SKEYID_e 只有 20：按附录 B 扩。
        let keys = IKEv1Phase1Keys.derive(hash: .sha1, encryption: .tripleDES, psk: Array("k".utf8),
                                          sharedSecret: randomBytes(128), nonceI: randomBytes(16), nonceR: randomBytes(16),
                                          cookieI: 1, cookieR: 2)
        XCTAssertEqual(keys.cipher.key.count, 24)
        XCTAssertEqual(keys.keymat(sharedSecret: nil, protocolID: 3, spi: 5, nonceI: [1], nonceR: [2], length: 56).count, 56)
    }

    func testGarbageNeverCrashes() throws {
        let cipher = IKEv1Cipher(algorithm: .aesCBC(keyBits: 128), key: randomBytes(16))
        let iv = randomBytes(16)
        let valid = try IKEv1Message.encodeEncrypted(header, payloads: payloads, cipher: cipher, iv: iv).bytes
        let plain = IKEv1Message.encode(header, payloads: payloads)
        for message in [valid, plain] {
            for length in 0..<message.count { _ = try? IKEv1Message.decode(Array(message.prefix(length)), cipher: cipher, iv: iv) }
        }
        for _ in 0..<3000 {
            var mutated = Bool.random() ? plain : valid
            for _ in 0..<Int.random(in: 1...6) { mutated[Int.random(in: 0..<mutated.count)] = .random(in: .min ... .max) }
            _ = try? IKEv1Message.decode(mutated, cipher: cipher, iv: iv)
            for payload in (try? IKEv1Message.decode(mutated, cipher: nil, iv: nil))?.payloads ?? [] {
                _ = try? IKEv1SA(body: payload.body)
                _ = try? IKEv1Attribute.decode(payload.body[...])
            }
        }
    }
}
