import Foundation
import XCTest

/// 源码守卫：阴影四周均匀散开，不往下偏（2026-12-31 定）。
///
/// `NSShadow` / `CALayer` 的 `shadowOffset` 只写 `.zero`，SwiftUI 的 `.shadow` 不写 `x`、`y`，
/// `CGContext.setShadow` 的 `offset` 只写 `.zero`。扫 `Sources/UDesignKit`；uTerm 有同类的一条管它自己的源码。
final class EvenShadowGuardTests: XCTestCase {
    private static let pattern = try! NSRegularExpression(
        pattern: #"\bshadowOffset\s*=(?!\s*\.zero\b)|\.shadow\([^\n]*\b[xy]:|setShadow\(offset:(?!\s*\.zero\b)"#)
    private static func isOffending(_ line: String) -> Bool {
        pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    func testShadowsSpreadEvenly() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/UDesignKit")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 50, "没扫到源码")
        var offenders: [String] = []
        for file in files {
            for (index, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if !trimmed.hasPrefix("//"), Self.isOffending(line) { offenders.append("\(file.lastPathComponent):\(index + 1)  \(trimmed)") }
            }
        }
        XCTAssertTrue(offenders.isEmpty, "阴影要四周均匀，不能偏向一边：\n" + offenders.joined(separator: "\n"))
    }

    func testGuardCanActuallyFail() {
        for line in ["layer.shadowOffset = CGSize(width: 0, height: -8)", ".shadow(color: .black, radius: 4, x: 0, y: 2)", "context.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 2,"] {
            XCTAssertTrue(Self.isOffending(line), line)
        }
        for line in ["layer.shadowOffset = .zero", ".shadow(color: .black.opacity(0.1), radius: 4)", "context.setShadow(offset: .zero, blur: 2)"] {
            XCTAssertFalse(Self.isOffending(line), line)
        }
    }
}
