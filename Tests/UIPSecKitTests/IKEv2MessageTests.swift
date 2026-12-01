import XCTest
@testable import UIPSecKit

final class IKEv2MessageTests: XCTestCase {
    private func keys(_ suite: IKESuite) -> IKESAKeys {
        IKESAKeys.derive(suite: suite, sharedSecret: randomBytes(32), nonceI: randomBytes(32), nonceR: randomBytes(32),
                         spiI: 1, spiR: 2)
    }

    private let samplePayloads: [IKEv2Payload] = {
        [
            .idi(IKEv2Identification(text: "client@example.com")),
            .idr(IKEv2Identification(text: "vpn.example.com")),
            .auth(method: 2, data: randomBytes(32)),
            .cp(IKEv2Configuration(type: IKEv2Configuration.request, attributes: [
                .init(type: IKEv2Configuration.Attribute.internalIP4Address, value: []),
                .init(type: IKEv2Configuration.Attribute.internalIP4DNS, value: []),
            ])),
            .sa(IKEv2Proposals.esp(spi: 0xCAFE_F00D)),
            .tsi([.any]),
            .tsr([TrafficSelector(ipProtocol: 6, startPort: 22, endPort: 22,
                                  start: IPv4Address(10, 0, 0, 0), end: IPv4Address(10, 0, 255, 255))]),
            .notify(IKEv2Notify(type: IKEv2NotifyType.espTFCPaddingNotSupported)),
            .delete(protocolID: IKEv2Proposal.protocolESP, spis: [[1, 2, 3, 4]]),
        ]
    }()

    func testPlainMessageRoundTrip() throws {
        let header = IKEv2Header(initiatorSPI: 0x0102_0304_0506_0708, responderSPI: 0, exchange: .ikeSAInit,
                                 flags: IKEv2Header.flagInitiator, messageID: 0)
        let payloads: [IKEv2Payload] = [
            .sa(IKEv2Proposals.ike()),
            .ke(group: DHGroup.ecp256.rawValue, data: DHGroup.ecp256.makeKeyPair().publicValue),
            .nonce(randomBytes(32)),
            .notify(IKEv2Notify(type: IKEv2NotifyType.natDetectionSourceIP, data: randomBytes(20))),
        ]
        let bytes = IKEv2Message.encode(header: header, payloads: payloads)
        let (decodedHeader, decoded) = try IKEv2Message.decode(bytes)
        XCTAssertEqual(decodedHeader, header)
        XCTAssertEqual(decoded, payloads)
        // 服务器回的提议每类变换只能有一个；原样回我们的整份提议算不合法。
        XCTAssertThrowsError(try IKEv2Proposals.selectedIKE([IKEv2Proposals.ike()[0]]))
        let reply = IKEv2Proposal(number: 1, protocolID: IKEv2Proposal.protocolIKE, spi: [], transforms: [
            IKEv2Transform(.encryption, 20, keyLength: 256), IKEv2Transform(.prf, 5), IKEv2Transform(.dh, 19),
        ])
        XCTAssertEqual(try IKEv2Proposals.selectedIKE([reply]),
                       IKESuite(encryption: .aesGCM16(keyBits: 256), prf: .hmacSHA256, integrity: nil, dh: .ecp256))
    }

    func testEncryptedMessageRoundTripEverySuite() throws {
        let suites = [
            IKESuite(encryption: .aesGCM16(keyBits: 256), prf: .hmacSHA256, integrity: nil, dh: .ecp256),
            IKESuite(encryption: .aesCBC(keyBits: 128), prf: .hmacSHA256, integrity: .hmacSHA256_128, dh: .modp2048),
            IKESuite(encryption: .aesCBC(keyBits: 256), prf: .hmacSHA1, integrity: .hmacSHA1_96, dh: .curve25519),
        ]
        for suite in suites {
            let keys = keys(suite)
            let header = IKEv2Header(initiatorSPI: 1, responderSPI: 2, exchange: .ikeAuth,
                                     flags: IKEv2Header.flagInitiator, messageID: 1)
            let bytes = try IKEv2Message.encodeEncrypted(header: header, payloads: samplePayloads, keys: keys.outbound)
            XCTAssertEqual(try IKEv2Message.decode(bytes).header, header)
            XCTAssertEqual(try IKEv2Message.decrypt(bytes, keys: keys.outbound), samplePayloads, "\(suite)")
            // 用另一个方向的钥匙解：完整性不过，抛错而不是给出乱码。
            XCTAssertThrowsError(try IKEv2Message.decrypt(bytes, keys: keys.inbound))
        }
    }

    func testTruncatedAndRandomInputNeverCrashes() throws {
        let suite = IKESuite(encryption: .aesCBC(keyBits: 128), prf: .hmacSHA256, integrity: .hmacSHA256_128, dh: .ecp256)
        let keys = keys(suite)
        let header = IKEv2Header(initiatorSPI: 1, responderSPI: 2, exchange: .ikeAuth, flags: 0, messageID: 3)
        let valid = try IKEv2Message.encodeEncrypted(header: header, payloads: samplePayloads, keys: keys.inbound)
        let plain = IKEv2Message.encode(header: header, payloads: samplePayloads)
        for message in [valid, plain] {
            for length in 0..<message.count {
                let prefix = Array(message.prefix(length))
                _ = try? IKEv2Message.decode(prefix)
                _ = try? IKEv2Message.decrypt(prefix, keys: keys.inbound)
            }
        }
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            var mutated = Bool.random(using: &generator) ? plain : valid
            for _ in 0..<Int.random(in: 1...6) {
                mutated[Int.random(in: 0..<mutated.count)] = UInt8.random(in: .min ... .max)
            }
            _ = try? IKEv2Message.decode(mutated)
            _ = try? IKEv2Message.decrypt(mutated, keys: keys.inbound)
            _ = try? IKEv2Message.decode(randomBytes(Int.random(in: 0..<200)))
        }
    }
}
