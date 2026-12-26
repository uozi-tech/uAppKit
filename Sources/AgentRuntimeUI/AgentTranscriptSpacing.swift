import SwiftUI

/// 消息流的间距：连续的工具调用挨在一起成一组，其余各行隔开。
///
/// 模型常常一条消息只发一个调用，十步就是十行；都按消息的间距排，工具记录会比回答还占地方。
enum AgentTranscriptSpacing {
    /// 同一组工具调用之间。也是消息流的行距，别的行自己再加 `beforeGroup`。
    static let withinGroup: CGFloat = 2
    static let beforeGroup: CGFloat = 16
    static let insets = EdgeInsets(top: 8, leading: 14, bottom: beforeGroup, trailing: 14)

    /// 接着上一行的工具调用往下排的行：自己没有文字，上一行也以工具调用收尾。
    static func continuedToolRows(_ items: [AgentTranscriptItem]) -> Set<UUID> {
        var continued: Set<UUID> = []
        var previousEndsWithTools = false
        for item in items {
            switch item.kind {
            case .user:
                previousEndsWithTools = false
            case .assistant(let text, let calls):
                if text == nil, previousEndsWithTools { continued.insert(item.id) }
                previousEndsWithTools = !calls.isEmpty
            case .orphanToolResult:
                if previousEndsWithTools { continued.insert(item.id) }
                previousEndsWithTools = true
            }
        }
        return continued
    }
}
