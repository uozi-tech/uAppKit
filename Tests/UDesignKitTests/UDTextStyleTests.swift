#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import UDesignKit

/// 文字样式的行高在 SwiftUI 与 AppKit 里都要是声明的那个数，中英文一样。
@MainActor
final class UDTextStyleTests: XCTestCase {
    private static let styles: [(String, UDTextStyle)] = [
        ("page", .page), ("section", .section), ("reading", .reading), ("body", .body), ("emphasis", .emphasis),
        ("note", .note), ("label", .label), ("code", .code), ("metric", .metric),
    ]

    func testSizesAreWholeStepsAndNotTooSmallForChinese() {
        for (name, style) in Self.styles {
            XCTAssertEqual(style.size, style.size.rounded(), name)
            XCTAssertGreaterThanOrEqual(style.size, 11, name)
            XCTAssertGreaterThan(style.extraLeading, 0, "\(name) 的行高要比字体自身的大，否则声明的行高不起作用")
        }
    }

    func testLineHeightInSwiftUI() {
        for (name, style) in Self.styles {
            for sample in ["Branch", "分支", "合并 main"] {
                XCTAssertEqual(height(Text(sample).udTextStyle(style)), style.line, accuracy: 0.5, "\(name) \(sample)")
                XCTAssertEqual(height(Text("\(sample)\n\(sample)\n\(sample)").udTextStyle(style)), style.line * 3, accuracy: 1, "\(name) \(sample) 三行")
            }
        }
    }

    func testLineHeightInAppKit() {
        for (name, style) in Self.styles {
            for sample in ["Branch", "分支"] {
                let label = NSTextField(labelWithAttributedString: .init(string: sample, attributes: style.attributes(color: .labelColor)))
                XCTAssertEqual(label.fittingSize.height, style.line, accuracy: 0.5, "\(name) \(sample)")
            }
        }
    }

    private func height(_ view: some View) -> CGFloat {
        NSHostingView(rootView: view.fixedSize()).fittingSize.height
    }
}
#endif
