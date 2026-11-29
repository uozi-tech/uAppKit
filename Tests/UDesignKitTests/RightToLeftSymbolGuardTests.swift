import Foundation
import XCTest

/// 源码守卫：从右到左（RTL）界面语言下会指反的方向图标。
///
/// `chevron.right` / `chevron.left` / `arrow.right` / `arrow.left` 是**物理方向**的 SF Symbol，
/// RTL 下不镜像：展开箭头收起时还朝右、后退键还朝左，和镜像过的布局正好反着。要用会随界面方向
/// 翻转的 `chevron.forward` / `chevron.backward` / `arrow.forward` / `arrow.backward`。
/// 展开箭头就是 `chevron.forward` + `rotationEffect(90)`：`rotationEffect` 在 RTL 下自己也镜像，
/// 两种方向都朝下，不用按 `layoutDirection` 分支（2026-11-29 用 ImageRenderer 实测）。
///
/// 扫 `Sources/` 下全部 .swift（含 `#Preview` 与组件画廊：消费方照抄的就是它们）。
/// uTerm 有同名的一条（`RightToLeftLayoutLintTests`）管它自己的源码。
final class RightToLeftSymbolGuardTests: XCTestCase {

    /// 只认**整个名字**就是这四个的字面量：`chevron.left.forwardslash.chevron.right`、
    /// `arrow.left.arrow.right` 这类组合图标本身不表示前进后退，不拦。
    private static let pattern = try! NSRegularExpression(pattern: #""(chevron|arrow)\.(left|right)""#)

    func testNoPhysicalDirectionSymbols() throws {
        var offenders: [String] = []
        for file in try Self.sourceFiles() {
            let source = try String(contentsOf: file, encoding: .utf8)
            for (index, line) in source.components(separatedBy: "\n").enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") { continue }
                if Self.pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                    offenders.append("\(file.lastPathComponent):\(index + 1)  \(trimmed)")
                }
            }
        }
        XCTAssertTrue(offenders.isEmpty, """
            物理方向的 SF Symbol 在从右到左的界面语言下不镜像（\(offenders.count) 处）：
            \(offenders.joined(separator: "\n"))
            换成 chevron.forward / chevron.backward / arrow.forward / arrow.backward。
            """)
    }

    /// 守卫自身要能失败：模式认得出单独的物理方向名字、放过组合图标；源码目录要真的扫到文件。
    func testGuardCanActuallyFail() throws {
        func hits(_ s: String) -> Bool {
            Self.pattern.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }
        XCTAssertTrue(hits(#"Image(systemName: "chevron.right")"#))
        XCTAssertTrue(hits(#"UDGlyphButton(icon: .sf("chevron.left"))"#))
        XCTAssertFalse(hits(#"Image(systemName: "chevron.forward")"#))
        XCTAssertFalse(hits(#".sf("chevron.left.forwardslash.chevron.right")"#))
        XCTAssertFalse(hits(#"Image(systemName: "arrow.left.arrow.right")"#))
        XCTAssertGreaterThan(try Self.sourceFiles().count, 100, "源码目录没扫到文件，守卫已失效：\(Self.sourcesRoot.path)")
    }

    private static var sourcesRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // UDesignKitTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // <包根>
            .appendingPathComponent("Sources")
    }

    private static func sourceFiles() throws -> [URL] {
        guard let e = FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil) else { return [] }
        return e.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }
}
