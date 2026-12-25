# 文字排版

字号、行高、字重绑在 `UDTextStyle`（`Sources/UDesignKit/Tokens/UDTextStyle.swift`），SwiftUI 和 AppKit 取同一份数值。
新写或迁移界面时用它，不再写 `.font(.system(size:))` 加 `.lineSpacing`。

| 样式 | 字号 / 行高 | 用在 |
|---|---|---|
| `.page` | 20 / 26，600 | 页标题 |
| `.section` | 15 / 20，600 | 小节标题 |
| `.reading` | 14 / 22 | 长文：AI 回答、PR 正文 |
| `.body` / `.emphasis` | 13 / 18，400 / 600 | 界面正文、行标题 / 分组标题 |
| `.note` | 12 / 17 | 说明文字 |
| `.label` | 11 / 15 | 标签、列头、时间 |
| `.code` | 12 / 18，等宽 | 代码、路径 |
| `.metric` | 11 / 15，等宽 | 数值、工具调用 |

```swift
Text(hint).udTextStyle(.note).foregroundStyle(UD.text3)
NSAttributedString(string: hint, attributes: UDTextStyle.note.attributes(color: UDNSColor.text3))
```

## 规则

- **不设半档**（11.5、12.5），中文不小于 11；再小的只留给键帽、计数这类纯数字和字母。图标、欢迎页大字、终端、编辑器、diff 不受这张表限制。
- **先用间距分层级**：标题离下文近、离上文远；同一组 4，组与组之间 20 以上。能用间距分开就不画分隔线。
- **长文限宽** `UDTextStyle.readingMaxWidth`（40 个汉字）；行内代码用 `readingCodeSize`，比正文小一号。
- **不加字距。** 系统字体已按字号自带字距，再收会连汉字一起挤；只有全大写英文小标签可以拉开。
- **中英文之间**：系统会自动留约 1/8 个汉字宽。自己写的文案照旧敲空格，用户内容不改。

## 行高

TextKit 固定行高时把空隙全放在字的上面，SwiftUI 的 `.lineHeight(.exact)` 全放在下面。`udTextStyle(_:)` 和
`attributes(color:)` 已经挪回中间；自己排时也要处理，否则单行文字在按钮和气泡里会偏。

长文视图（`UDAgentIncrementalMarkdown`）用 `lineSpacing = extraLeading`，行距相同，首行上方不留空。
