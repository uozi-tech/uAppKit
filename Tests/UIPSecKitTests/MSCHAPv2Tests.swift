import XCTest
@testable import UIPSecKit

/// RFC 2759 §9.2 与 RFC 3079 §3.5.3 的例子，以及 RFC 1320 的 MD4 测试串。
final class MSCHAPv2Tests: XCTestCase {
    private func hex(_ text: String) -> [UInt8] {
        let clean = text.replacingOccurrences(of: " ", with: "")
        return stride(from: 0, to: clean.count, by: 2).map {
            let start = clean.index(clean.startIndex, offsetBy: $0)
            return UInt8(clean[start..<clean.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    func testMD4() {
        XCTAssertEqual(MD4.hash([]), hex("31d6cfe0d16ae931b73c59d7e0c089c0"))
        XCTAssertEqual(MD4.hash(Array("abc".utf8)), hex("a448017aaf21d8525fc10ae87aa6729d"))
        XCTAssertEqual(MD4.hash(Array("12345678901234567890123456789012345678901234567890123456789012345678901234567890".utf8)),
                       hex("e33b4ddc9c38f2199c3e7b164fcc0536"))
    }

    func testRFC2759Example() throws {
        let challengeHash = MSCHAPv2.challengeHash(
            peerChallenge: hex("21 40 23 24 25 5E 26 2A 28 29 5F 2B 3A 33 7C 7E"),
            authenticatorChallenge: hex("5B 5D 7C 7D 7B 3F 2F 3E 3C 2C 60 21 32 26 26 28"), username: "User")
        XCTAssertEqual(challengeHash, hex("D0 2E 43 86 BC E9 12 26"))
        let passwordHash = MSCHAPv2.passwordHash("clientPass")
        XCTAssertEqual(passwordHash, hex("44 EB BA 8D 53 12 B8 D6 11 47 44 11 F5 69 89 AE"))
        let ntResponse = try MSCHAPv2.ntResponse(challengeHash: challengeHash, passwordHash: passwordHash)
        XCTAssertEqual(ntResponse, hex("82 30 9E CD 8D 70 8B 5E A0 8F AA 39 81 CD 83 54 42 33 11 4A 3D 85 D6 DF"))
        XCTAssertEqual(MSCHAPv2.authenticatorResponse(passwordHash: passwordHash, ntResponse: ntResponse,
                                                      challengeHash: challengeHash),
                       "S=407A5589115FD0D6209F510FE9C04566932CDA56")
        // RFC 3079 §3.5.3：同一组输入的 MasterKey 与发送密钥（128 位）。例子是按服务器一侧算的（Magic3）。
        XCTAssertEqual(MSCHAPv2.masterKey(passwordHash: passwordHash, ntResponse: ntResponse),
                       hex("FD EC E3 71 7A 8C 83 8C B3 88 E5 27 AE 3C DD 31"))
        XCTAssertEqual(MSCHAPv2.asymmetricStartKey(master: MSCHAPv2.masterKey(passwordHash: passwordHash, ntResponse: ntResponse),
                                                   magic: MSCHAPv2.magic3),
                       hex("8B 7C DC 14 9B 99 3A 1B A1 18 CB 15 3F 56 DC CB"))
    }
}
