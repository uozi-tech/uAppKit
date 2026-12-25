#if canImport(AppKit)
import AppKit

/// SwiftUI 只在有辅助功能客户端时才生成 AX 树。开发机上常驻的窗口工具会顺带打开它，
/// 专门跑测试的机器（Mac Studio）上没有，查 AX 树的测试就只看到一个空的 AXGroup。
/// 这些测试在 `class func setUp()` 里调一次，不依赖机器环境。
@MainActor
enum UDAccessibilityTestSupport {
    static func enableAccessibilityTree() {
        NSApplication.shared.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
    }
}
#endif
