import XCTest
@testable import UIPSecKit

final class TunnelDNSTests: XCTestCase {
    /// 手写一个回答：问题段原样、一条 CNAME（压缩名）、一条 A。
    private func answer(id: UInt16, name: String, rcode: UInt16 = 0, address: [UInt8]? = [10, 1, 2, 3]) -> [UInt8] {
        let query = LwIPDNSResolver.query(name: name, id: id)
        var bytes = Array(query.prefix(2))
        bytes.appendU16(0x8180 | rcode)
        bytes.appendU16(1)
        bytes.appendU16(address == nil ? 0 : 2)
        bytes.appendU16(0)
        bytes.appendU16(0)
        bytes += query[12...]
        guard let address else { return bytes }
        bytes += [0xC0, 12]
        bytes.appendU16(5); bytes.appendU16(1); bytes.appendU32(60)
        let target: [UInt8] = [4] + Array("real".utf8) + [0xC0, 12]
        bytes.appendU16(UInt16(target.count)); bytes += target
        bytes += [0xC0, 12]
        bytes.appendU16(1); bytes.appendU16(1); bytes.appendU32(60); bytes.appendU16(4)
        bytes += address
        return bytes
    }

    func testParsesFirstARecordPastCNAME() throws {
        XCTAssertEqual(try LwIPDNSResolver.parse(answer(id: 7, name: "db.corp.internal"), id: 7), IPv4Address(10, 1, 2, 3))
    }

    func testIgnoresOtherQueriesAndReportsErrors() throws {
        XCTAssertNil(try LwIPDNSResolver.parse(answer(id: 7, name: "db"), id: 8))
        XCTAssertThrowsError(try LwIPDNSResolver.parse(answer(id: 7, name: "db", rcode: 3, address: nil), id: 7)) {
            XCTAssertEqual($0 as? LwIPDNSResolver.Failure, .init(reason: .nameError))
        }
        XCTAssertThrowsError(try LwIPDNSResolver.parse(answer(id: 7, name: "db", address: nil), id: 7)) {
            XCTAssertEqual($0 as? LwIPDNSResolver.Failure, .init(reason: .noAddress))
        }
    }

    func testGarbageNeverCrashes() {
        let valid = answer(id: 9, name: "a.b.c")
        for length in 0..<valid.count { _ = try? LwIPDNSResolver.parse(Array(valid.prefix(length)), id: 9) }
        for _ in 0..<2000 {
            var mutated = valid
            mutated[Int.random(in: 2..<mutated.count)] = .random(in: .min ... .max)
            _ = try? LwIPDNSResolver.parse(mutated, id: 9)
        }
    }
}
