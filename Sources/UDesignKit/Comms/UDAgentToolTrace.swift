import SwiftUI

/// 通用工具调用的一行轨迹（uTable `ToolCallCard` + `ToolResultCard` 合并收编）：默认收起成
/// 「图标 工具名 参数预览 · 状态」一行，点头部展开看完整参数与结果。出错的结果默认展开。
///
/// 收起时无底色、展开才抬升：一轮对话常有好几条调用，条条带灰底会把面板铺成一片灰。
/// 结果展示截到 `displayCap` 字符（巨文本布局卡死的教训），模型收到的是全文。
///
/// 命令类工具（要「运行 / 跳过」的终端卡）用 `UDToolCall`；这里是其余工具的缺省卡。
/// 纯展示组件：不依赖 AgentKit。
public struct UDAgentToolTrace: View {
    public enum Status: Equatable, Sendable {
        /// 模型发起了，还没轮到 / 正在审批。
        case pending
        case running
        case done
        case failed
    }

    let name: String
    let arguments: String
    let result: String?
    /// 调用方已知的结果长度（字符数）；nil 时现数 `result.count`。
    let resultLength: Int?
    let status: Status
    let resultLabel: (Int) -> String

    @State private var expanded: Bool

    public static let displayCap = 1200

    /// - Parameter resultLength: 结果的字符数，调用方手里已有（存结果时数过一次）就传进来。
    ///   `String.count` 要从头数到尾，几十 KB 的结果每次重绘都数一遍；nil 时照旧现数。
    public init(name: String, arguments: String, result: String? = nil, resultLength: Int? = nil, status: Status,
                resultLabel: @escaping (Int) -> String = { String(localized: "\($0) 字符", bundle: ModuleBundle.bundle, comment: "工具结果的字符数") }) {
        self.name = name
        self.arguments = arguments
        self.result = result
        self.resultLength = resultLength
        self.status = status
        self.resultLabel = resultLabel
        _expanded = State(initialValue: status == .failed)
    }

    public var body: some View {
        // 同一帧里头部字符数与展开后的截断提示共用一次长度解析，未传 `resultLength` 时也不数两遍。
        let resolvedLength = result.map { resultLength ?? $0.count }
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                header(resultLength: resolvedLength).contentShape(Rectangle())
            }
            .buttonStyle(.udPlain)

            if expanded {
                if !arguments.isEmpty, arguments != "{}" {
                    argumentsBody
                }
                if let result {
                    Text(Self.truncated(result, length: resolvedLength))
                        .udTextStyle(.metric)
                        .foregroundStyle(status == .failed ? UD.danger : UD.text2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, expanded ? 10 : 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: UD.Radius.md).fill(expanded ? UD.panelHi : Color.clear) }
        .overlay {
            RoundedRectangle(cornerRadius: UD.Radius.md)
                .stroke(status == .failed ? Self.failedStroke : Color.clear, lineWidth: 1)
        }
        // `expanded` 的初值只在第一次建视图时取：调用开始时是 pending / running，后来才变成 failed，
        // 不跟着状态走的话「出错默认展开」永远不会发生。用户自己收起后不再强行展开（只认变成 failed 那一下）。
        .onChange(of: status) { old, new in
            if Self.shouldAutoExpand(from: old, to: new) { expanded = true }
        }
    }

    /// 参数全文。短的照旧整段铺开；长的（整个文件的写入内容）限高内滚，`Text` 排 1MB 要 2 秒多。
    @ViewBuilder
    private var argumentsBody: some View {
        if arguments.utf8.count <= Self.displayCap {
            Text(arguments)
                .udTextStyle(.metric)
                .foregroundStyle(UD.text3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                // 参数与结果是 JSON / 工具输出：从右到左的界面语言下也左起。
                .environment(\.layoutDirection, .leftToRight)
        } else {
            UDLongText(text: arguments, fontSize: UDTextStyle.metric.size, color: UD.text3, maxHeight: Self.argumentsMaxHeight)
        }
    }

    /// 长参数限高内滚的上限。
    private static let argumentsMaxHeight: CGFloat = 240

    /// 状态从别的变成 `failed` 时自动展开（单测守它）。
    static func shouldAutoExpand(from old: Status, to new: Status) -> Bool {
        old != .failed && new == .failed
    }

    private static let failedStroke = UD.danger.opacity(0.4)

    private func header(resultLength: Int?) -> some View {
        HStack(spacing: 6) {
            statusGlyph
            Text(name)
                .udTextStyle(.metric)
                .foregroundStyle(status == .failed ? UD.danger : UD.text2)
            if !expanded, !arguments.isEmpty, arguments != "{}" {
                Text(arguments.udSingleLineHead)
                    .udTextStyle(.metric)
                    .foregroundStyle(UD.text3)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if let resultLength {
                Text(resultLabel(resultLength))
                    .udTextStyle(.label)
                    .foregroundStyle(UD.text3)
            }
            // `chevron.forward`：收起时朝「前」（从右到左的界面语言下朝左），转 90° 朝下。
            // `rotationEffect` 在 RTL 下自己也镜像，两种方向都不用分支；`chevron.right` 在 RTL 下不镜像。
            Image(systemName: "chevron.forward")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(UD.text4)
                .rotationEffect(.degrees(expanded ? 90 : 0))
        }
    }

    @ViewBuilder
    private var statusGlyph: some View {
        switch status {
        case .pending:
            Image(systemName: "circle.dashed").font(.system(size: 10)).foregroundStyle(UD.text4)
        case .running:
            ProgressView().controlSize(.mini)
        case .done:
            Image(systemName: "wrench.and.screwdriver").font(.system(size: 10)).foregroundStyle(UD.accentInk)
        case .failed:
            Image(systemName: "exclamationmark.triangle").font(.system(size: 10)).foregroundStyle(UD.danger)
        }
    }

    /// - Parameter length: 调用方已知的总字数；nil 时现数。
    static func truncated(_ content: String, length: Int? = nil) -> String {
        let count = length ?? content.count
        guard count > displayCap else { return content }
        // 总字数先转成 String 再插：保持原先不带千分位的写法（只在超过 displayCap 时出现，英文恒为复数）。
        let total = String(count)
        return String(content.prefix(displayCap)) + "\n" + String(localized: "… 已截断（全文 \(total) 字符，模型可见完整内容）", bundle: ModuleBundle.bundle)
    }
}
