# 从 SwiftUI 迁到 AppKit

三个 app 的界面要逐步改成 AppKit（iOS 用 UIKit）实现。`UDesignKit` 先提供原生控件，各 app 按界面迁移；
迁移期间 SwiftUI 版控件的 API 和行为不变，全部迁完再删。

## 第一批：按钮与选择类控件

都在 `Sources/UDesignKit/Native/`，仅 macOS。

| SwiftUI | AppKit | 用户操作的回调 |
|---|---|---|
| `UDButton` | `UDButtonView` | `onPress` |
| `UDIconButton` | `UDIconButtonView` | `onPress` |
| `UDRefreshButton` | `UDRefreshButtonView` | `onPress`（刷新中不触发） |
| `UDGlyphButton` | `UDGlyphButtonView` | `onPress` |
| `UDToggle` | `UDToggleView` | `onChange(Bool)` |
| `UDCheckbox` | `UDCheckboxView` | `onChange(Bool)` |
| `UDTriCheckbox` | `UDTriCheckboxView` | `onPress`，下一个状态由调用方写回 `triState` |
| `UDPillToggle` | `UDPillToggleView` | `onPress`，结果由调用方写回 `isOn` |
| `UDSegmented` | `UDSegmentedView` | `onChange(Value)` |
| `UDSlider` | `UDSliderView` | `onChange(Double)` |
| `UDStepper` | `UDStepperView` | `onChange(Value)` |

## 第二批：输入框

| SwiftUI | AppKit | 用户操作的回调 |
|---|---|---|
| `UDTextField` | `UDTextFieldView` | `onChange(String)`、`onSubmit`、`onCancel`、`onFocusChange(Bool)` |
| `UDSearchField` | `UDSearchFieldView` | 同上 |
| `UDTextArea` | `UDTextAreaView` | `onChange(String)`、`onCancel`、`onFocusChange(Bool)` |

- **中文输入法**：组字期间 `text` 和 `onChange` 都不变，选定候选词后一次给出结果；期间写回旧值不会打断组字。
- **焦点**：`autoFocus: true` → 调 `focus()`，还没进窗口也可以先调；`@FocusState` → `isFocused` / `onFocusChange`。
  点输入框外面照旧退出编辑。
- **回车与 esc**：没设 `onSubmit` / `onCancel` 时，会按下窗口里 `keyEquivalent` 为回车 / esc 的按钮，对话框不用另外接线。
- **宽高**：宽度一律由约束决定（`UDSearchField(width:)` 改成自己加宽度约束）；多行框的高度随内容在 `minHeight`...`maxHeight` 间变。

## 第三批：下拉、菜单、弹窗

| SwiftUI | AppKit |
|---|---|
| `UDSettingsPicker` | `UDPickerView`，默认向右展开；放在设置行行尾时传 `menuAlignment: .trailing` |
| `UDDropdown` + `UDMenu` | `UDDropdownMenu`，`toggle(from:)` 挂到任意按钮上；菜单项仍是 `UDMenuItem` |
| `UDModal` | `UDModalView(content:width:onDismiss:)` |
| `UDConfirmModal` | `UDModalView.confirm(…)` |
| `Text` | `UDLabel(_:style:color:)`，字号行高取 `UDTextStyle`（见 `typography.md`） |
| `Image(systemName:)` | `UDSymbolView` |
| `UDLinearBar` / `UDIndeterminateBar` | `UDLinearBarView` / `UDIndeterminateBarView` |

弹窗内容用 `UDDialogStack` 拼：标题、若干行、右下按钮，边距和间距都在里面；`row` 横排、`group` 竖排、`footer` 按钮行。

```swift
let content = UDDialogStack(title: "重命名仓库", rows: [hint, field],
                            footer: UDDialogStack.footer(message: problem, buttons: [cancel, save]))
let modal = UDModalView(content: content, width: 400) { … }
```

- 弹窗铺满父视图，自己居中：窗口变窄时卡片跟着变窄，内容太高时在卡片里滚。
- 弹窗弹出时接管键盘：回车按下 `keyEquivalent` 为回车的按钮，底下的列表收不到按键；关掉后焦点还给原来的控件。
- 外壳还是 SwiftUI 时，把整个 `UDModalView` 铺进去（`NSViewRepresentable`，`sizeThatFits` 直接用提议的尺寸），
  不要只把内容放进 `UDModal`：后者要 SwiftUI 量内容高，坑见下面「界面外壳还是 SwiftUI 时」。

## 第四批：设置页、徽标、侧栏

| SwiftUI | AppKit |
|---|---|
| `UDSettingsScroll` + `UDSettingsPageHeader` | `UDSettingsPageView(title:subtitle:sections:)` |
| `UDSettingsGroup` | `UDSettingsGroupView(title:rows:footer:)`，会增减的列表用 `setRows` |
| `UDSettingsRow` / `UDSettingsListRow` / `UDSettingsEmptyRow` | `UDSettingsRowView` / `UDSettingsListRowView` / `UDSettingsEmptyRowView` |
| `.udSettingsNested()` / `.udSettingsRowPadding()` | `UDSettingsRowView(isNested: true)` / `UDSettingsBlockView(_:)` |
| `UControlSettingsSections` | `UControlSettingsSectionsView`（在 `UControlKitUI`） |
| `UDSettingsStatusLabel` / `UDSettingsInlineNote` | `UDSettingsStatusView` / `UDSettingsNoteView` |
| `UDSettingsNumberField` / `UDSettingsMoreMenu` | `UDNumberFieldView` / `UDMoreButtonView` |
| `UDGroupChip` / `UDCountBadge` / `UDKbd` | `UDBadgeView(chip:)` / `(count:)` / `(key:)` |
| `UDHostDot` | `UDStatusDotView` |
| `UDSidebarRow` | `UDSidebarRowView` |
| `UIcon` / `UIconRefView` | `UDIconRefImageView` |
| `UDAccentSwatches` | `UDAccentSwatchesView` |

`AgentProviders` 里的 `ProviderEditorForm` 对应 `ProviderEditorFormView`（模型服务的新增 / 编辑表单）。

窗口标签条、编辑组标签条用 `UPaneGroups` 的 `UTabStripView`（对应 `UWindowTabStrip`）：标签用 `show(_:activeTabID:)` 给，样子由 `descriptor` 逐枚求值，右键菜单给 `NSMenu`；跨窗口拖标签时各条共用一份 `UPaneDragState`。

分屏区域用 `UPaneGroupView`（对应 `UPaneGroupArea`，同一个 `UPaneGroupsModel`）：`content` 对每个标签只调一次，返回的视图跟着标签走，分屏、换组只改位置；切到后台的面板是隐藏的。面板自己观察数据，自己让内容能压窄。单独的分隔条用 `UPaneSplitterView`。

助手面板用 `AgentRuntimeUI` 的 `UDAgentPanelView`（对应 `UDAgentPanel`，同一个会话对象）：标题栏由 app 自己放在上面，输入区工具栏放 `UDComposerModelMenuView` 和 `UDComposerEffortMenuView`，历史对话用 `UDAgentHistoryButton`。助手文字的画法用 `makeMessage` 换，视图实现 `UDAgentMessageRendering`：流式输出时会反复收到越来越长的全文，高度用自动布局撑出来。只要其中一块时可以单独用 `UDAgentTranscriptView`、`UDAgentComposerView`、`UDAgentToolTraceView`、`UDAgentApprovalCardView`。

用 `cacheDisplay` / `layer.render` 截的图里，深色下 `NSTextField` 的半透明文字会偏亮（文字被画了两遍），屏幕上没有这个问题，对照颜色时别被它误导。

一段观察里会建子视图或调外面给的闭包时，用 `UDObservation(reading:apply:)`：只跟踪 `reading` 里读到的属性。

放任意内容的下拉面板用 `UDDropdownPanel`，触发器用 `UDDropdownTriggerView`，面板里的动作行用 `UDPanelActionView`。
多行输入框要在框内底部放工具条时设 `UDTextAreaView.footer`；`UDDropdownMenu` 开着时会跟着 `items` 里读到的数据更新。

另有 SwiftUI 版没有的 `UDSplitButtonView`（主动作 + 下拉）、`UDRailButtonView`（图标导航轨的一格）、`UDRadioCardsView`（带说明的单选卡片），以及输入框右侧的 `trailingButton`（「选择…」，和框同高）。

设置行的右侧控件没有读屏名字时自动借行标题；行和分组 `isHidden` 后不占位，一组里的行全藏起来时卡片也不画。

## 颜色和字体

颜色用 `UDNSColor`，没有收进去的写 `NSColor(UD.xxx)`；文字用 `UDLabel` 或 `UDTextStyle`，不写死字号。

## 写法

```swift
let save = UDButtonView("保存") { [weak self] in self?.model.save() }
save.keyEquivalent = "\r"

let darkMode = UDToggleView(accessibilityName: "深色模式") { [weak self] in self?.model.darkMode = $0 }

// 代替 SwiftUI 的自动刷新：读到的 @Observable 属性变了就重跑。持有它才有效。
observation = UDObservation { [weak self] in
    guard let self else { return }
    darkMode.isOn = model.darkMode
    save.isEnabled = model.canSave
}
```

和 SwiftUI 版的差别：

- **没有 Binding。** 代码给 `isOn` / `selection` / `value` 赋值只更新界面，不触发回调，所以上面这种双向写法不会来回触发。
- **快捷键**：`.keyboardShortcut(.defaultAction)` → `keyEquivalent = "\r"`，`.cancelAction` → `"\u{1b}"`，
  带修饰键的再设 `keyEquivalentModifierMask`。
- **禁用**：`.disabled(true)` → `isEnabled = false`。SwiftUI 会往下传给整棵子树，AppKit 要逐个设。
- **强调色**：`tint` 为 nil 时跟随用户选的强调色；SwiftUI 版的默认值是固定蓝。
- **读屏名字**：放在 `UDSettingsRowView` 里自动取行标题；别处要自己传 `accessibilityName` 或调 `setAccessibilityLabel(_:)`。
  分段控件对读屏是单选按钮组（SwiftUI 版是一组按钮），界面测试按 `radioButtons` 找。
- **工具条里的小控件**：`UDSegmentedView(height: 24)`、`UDPickerView(height: 24)`；放不下时给分段的 `symbol` 赋值就只剩图标，
  `UDPickerView.buttonLabel` 让按钮上的字比菜单里的短。
- **尺寸**：控件有 `intrinsicContentSize`，放进 `NSStackView` 或约束即可；整宽按钮传 `fillsWidth: true` 再约束左右两边。

## 圆角浮层

- 透出窗口后面的 `NSVisualEffectView`（默认的 `.behindWindow`）要用 `maskImage` 裁圆角。图层的 `cornerRadius` 裁不到它，四角会露出直角的底。
  `.withinWindow` 的不受影响，图层圆角就够。
- 自己在透明窗口里画落影时，四周至少留「2.5 倍半径 + 偏移」，否则阴影会在窗口边上被切成直边。`UDPanelHost.inset` 就是这么定的。
- 阴影、光晕四周均匀散开，不往下偏：`shadowOffset = .zero`，SwiftUI 的 `.shadow` 不写 `x`、`y`（`EvenShadowGuardTests` 会拦）。
- 浮层不用系统的窗口阴影（`hasShadow`）：它沿轮廓自带一圈深色的线。自己画，浓度取 `UD.panelShadowOpacity`，深浅色相同。

## 自适应

SwiftUI 会自己处理的伸缩，AppKit 要靠约束和优先级。每迁完一个界面都检查一遍（在 Mac Studio 上跑）：

- **窗口拖窄**：带文字的控件横向抗压是 490，低于窗口保持大小的 500，所以先截断文字、不会顶住窗口。
  自己加的 `NSTextField` 也要调低，默认的 750 会让窗口拖不窄。
- **长文字与多语言**：不要写死宽度。勾选框文字折行、高度跟着变；按钮、胶囊、分段截断；分段宽度不够时先压最长的几段；
  搜索框很窄时先收起「⌘ K」提示。
- **文案变化**：改 `title` / `options` / `hint` / `isLoading` 后控件会重报尺寸，外层不要缓存旧的 frame。
- **从右到左**：用 `leading` / `trailing` 约束，不用 `left` / `right`；控件内部已按 `userInterfaceLayoutDirection` 镜像。
- **深浅色**：写进 `CALayer` 的 `cgColor` 不会自己变，在 `viewDidChangeEffectiveAppearance` 里重设。

- **文字和按钮同一行**：旁边的文字抗压要比按钮更低（`UDLabel(yieldsWidth: true)`）。两边都是 490 时，长路径会把按钮挤没。

控件自身由 `UDNativeAdaptiveLayoutTests` 和 `UDNativeInputTests` 看住。

## 界面外壳还是 SwiftUI 时

一个界面往往先迁内容、后迁外壳，中间靠 `NSViewRepresentable` 接起来。uGit「新建仓库」弹窗试迁时踩到的：

- **量高途中不能碰内层的 `NSHostingView`。** AppKit 内容里若还留着 SwiftUI 组件，`sizeThatFits` 里不要调
  `layoutSubtreeIfNeeded()`，会重入 SwiftUI 的更新，直接 abort。只取 `fittingSize`，内层组件设
  `sizingOptions = []` 并写死高度。
- **`layout()` 里不要直接 `invalidateIntrinsicContentSize()`。** 高度对不上会让窗口反复布局，直到 AppKit 抛
  「needing another Update Constraints」。放到下一轮，而且只在和上次报出去的尺寸不同时才做。
- **SwiftUI 会拿几种宽度来试**，最后一次不一定是采用的那个，量完要把约束恢复成当前宽度。
- **Tab 顺序**要自己排：`UDKeyLoop.connect([name, description, saveButton])`。

## 设置页不用约束

`UDSettingsPageView` 以下（分组、行、`UDStackColumn`）都是给定宽度后从上往下一遍算完、直接摆 `frame`（`UDManualLayout.swift`）。
用约束时一行要三十来条，打开设置页的时间大半花在上面；只改一半更慢，每定一次行高整页都要重排。

- 行尾的控件照旧传进去就行。按钮、分段、开关、数字框自己报大小；其他视图、以及外面给它加过宽高约束的，会隔一层放，约束照常有效。
- 控件换了文字、选项或藏起来，行会跟着重排。自己写的视图用约束撑大小时也跟得上，不用通知。
- 往行、分组里另外 `addSubview` 再加约束是不行的：里面的位置由容器算。要自由排版用 `UDSettingsBlockView`。
- 铺满整块的底色和边框用 `updateLayer`，不用 `draw(_:)`：拉伸窗口时每一帧都会重画整块位图。
- 窗口里每多一个视图，系统就多建四条约束，没字的标签别放进去。
- 直接摆文字标签要用 `frame(forAlignmentRect:)`：标签的 `frame` 左右各宽 2pt，按 `intrinsicContentSize` 摆会被截成「…」。

**字体要重用**：绘制里用 `UDNSFont.font` / `mono` / `digits`，不要每次新建 `NSFont`。macOS 27 上反复新建偶尔会拿到坏的，
画字时抛「attempt to insert nil object」，那一块就空着。

## 截图对照

`cacheDisplay` 截的图不能当真：SwiftUI 的文字按屏幕倍率栅格化，1 倍屏上导成 2 倍图会糊；`NSTextField` 的半透明文字会被
画两遍，看着偏深。要看真实效果，截窗口合成后的画面。

## 改配色时

两版共用 `Controls/UDControlPalette.swift`，只改这一处。尺寸由 `UDNativeControlsTests` 和 `UDNativeInputTests` 里的 `testSizesMatchSwiftUIVersions` 看住：
新旧两版混排在同一界面时不会错位。

SwiftUI 版没有做成原生控件的外壳（`NSViewRepresentable`）：各 app 有几十处按钮挂着 `.keyboardShortcut`，
SwiftUI 的快捷键只认自己的 `Button`，换壳后这些快捷键可能失灵。

## 后续批次

1. AI 面板
2. 分屏标签
