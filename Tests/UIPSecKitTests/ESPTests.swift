import XCTest
@testable import UIPSecKit

final class ESPTests: XCTestCase {
    /// 一对互为镜像的 SA：a 发 b 收、b 发 a 收。
    private func pair(_ encryption: EncryptionAlgorithm, _ integrity: IntegrityAlgorithm?)
        -> (ESPSecurityAssociation, ESPSecurityAssociation) {
        let encLength = encryption.keyMaterialLength
        let integLength = integrity?.keyLength ?? 0
        let forward = ESPSecurityAssociation.Direction(spi: 0x1111, encryptionKey: randomBytes(encLength),
                                                       integrityKey: randomBytes(integLength))
        let backward = ESPSecurityAssociation.Direction(spi: 0x2222, encryptionKey: randomBytes(encLength),
                                                        integrityKey: randomBytes(integLength))
        return (ESPSecurityAssociation(encryption: encryption, integrity: integrity, outbound: forward, inbound: backward),
                ESPSecurityAssociation(encryption: encryption, integrity: integrity, outbound: backward, inbound: forward))
    }

    private let suites: [(EncryptionAlgorithm, IntegrityAlgorithm?)] = [
        (.aesGCM16(keyBits: 128), nil), (.aesGCM16(keyBits: 256), nil),
        (.aesCBC(keyBits: 128), .hmacSHA256_128), (.aesCBC(keyBits: 256), .hmacSHA512_256),
        (.aesCBC(keyBits: 128), .hmacSHA1_96), (.tripleDES, .hmacSHA1_96),
    ]

    func testRoundTripEverySuite() throws {
        for (encryption, integrity) in suites {
            let (a, b) = pair(encryption, integrity)
            for size in [20, 21, 40, 1360, 1400] {
                let packet = [UInt8](repeating: 0x45, count: 1) + randomBytes(size - 1)
                let wire = try a.encapsulate(packet)
                XCTAssertEqual(wire.u32(at: 0), 0x1111)
                XCTAssertEqual(try b.decapsulate(wire), packet, "\(encryption) \(size)")
                let reply = try b.encapsulate(packet)
                XCTAssertEqual(try a.decapsulate(reply), packet)
            }
        }
    }

    func testReplayAndTamperAreRejected() throws {
        let (a, b) = pair(.aesGCM16(keyBits: 128), nil)
        let wire = try a.encapsulate([0x45] + randomBytes(39))
        _ = try b.decapsulate(wire)
        XCTAssertThrowsError(try b.decapsulate(wire), "同一个序号收第二次")
        var tampered = try a.encapsulate([0x45] + randomBytes(39))
        tampered[tampered.count - 1] ^= 0x80
        XCTAssertThrowsError(try b.decapsulate(tampered))

        let (c, d) = pair(.aesCBC(keyBits: 128), .hmacSHA256_128)
        var cbc = try c.encapsulate([0x45] + randomBytes(39))
        cbc[12] ^= 1
        XCTAssertThrowsError(try d.decapsulate(cbc))
    }

    func testReplayWindowAcceptsReorderingWithinWindow() throws {
        let (a, b) = pair(.aesGCM16(keyBits: 128), nil)
        var packets: [[UInt8]] = []
        for _ in 0..<70 { packets.append(try a.encapsulate([0x45] + randomBytes(39))) }
        // 先收第 70 个，再收第 10 个（落在 64 个的窗口外）与第 20 个（窗口里）。
        _ = try b.decapsulate(packets[69])
        XCTAssertThrowsError(try b.decapsulate(packets[4]))
        XCTAssertNoThrow(try b.decapsulate(packets[20]))
        XCTAssertNoThrow(try b.decapsulate(packets[68]))
        XCTAssertThrowsError(try b.decapsulate(packets[68]))
    }

    func testGarbageNeverCrashes() {
        for (encryption, integrity) in suites {
            let (_, b) = pair(encryption, integrity)
            for length in 0..<120 {
                var bytes = randomBytes(length)
                if length >= 4 { bytes[0] = 0; bytes[1] = 0; bytes[2] = 0x11; bytes[3] = 0x11 }
                _ = try? b.decapsulate(bytes)
            }
        }
    }
}
