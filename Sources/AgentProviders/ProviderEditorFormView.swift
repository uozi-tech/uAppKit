#if os(macOS)
import AppKit
import UDesignKit

/// `ProviderEditorForm` 的 AppKit 版：名称、类型、Base URL、API Key（保存 / 移除）、测试连接，右下「保存」。
///
/// 保存的规则同 SwiftUI 版：不写库，`onSave` 拿到校验过的草稿；Key 框里还有没存的内容时，`onSave` 回来后替它存进钥匙串。
public final class ProviderEditorFormView: NSView {
    private let model: ProviderEditorModel
    private let requiresAPIKey: () -> Bool
    private let onSave: (ProviderDraft) -> Void

    private let nameField: UDTextFieldView
    private let kindControl: UDSegmentedView<ProviderKind>
    private let urlField: UDTextFieldView
    private let keyField: UDTextFieldView
    private let saveKeyButton: UDButtonView
    private let removeKeyButton: UDButtonView
    private let testButton: UDButtonView
    private let resultSymbol = NSStackView()
    private let resultLabel = UDLabel(style: .note, yieldsWidth: true)
    private let resultRow: NSStackView
    private let saveButton: UDButtonView
    private var observation: UDObservation?

    /// - Parameter requiresAPIKey: 测试连接时现问，本机服务可以不要 Key。
    public init(model: ProviderEditorModel, requiresAPIKey: @escaping () -> Bool = { true }, onSave: @escaping (ProviderDraft) -> Void) {
        self.model = model
        self.requiresAPIKey = requiresAPIKey
        self.onSave = onSave
        let bundle = ModuleBundle.bundle
        nameField = UDTextFieldView(label: String(localized: "名称", bundle: bundle), placeholder: String(localized: "例如 Anthropic", bundle: bundle)) {
            model.draft.name = $0
        }
        kindControl = UDSegmentedView(selection: model.draft.kind, options: ProviderKind.allCases.map { ($0, $0.displayName) }) { model.draft.setKind($0) }
        urlField = UDTextFieldView(label: "Base URL", monospaced: true) { model.draft.baseURL = $0 }
        keyField = UDTextFieldView(label: "API Key", monospaced: true, isSecure: true, revealable: true) { model.keyDraft = $0 }
        saveKeyButton = UDButtonView(String(localized: "保存 Key", bundle: bundle), style: .secondary) { model.saveKey() }
        removeKeyButton = UDButtonView(String(localized: "移除 Key", bundle: bundle), style: .ghost) { model.removeKey() }
        testButton = UDButtonView(String(localized: "测试连接", bundle: bundle), style: .secondary) {
            Task { await model.testConnection(requiresAPIKey: requiresAPIKey()) }
        }
        resultRow = UDDialogStack.row([resultSymbol, resultLabel], spacing: 6)
        saveButton = UDButtonView(String(localized: "保存", bundle: bundle))
        super.init(frame: .zero)
        resultRow.alignment = .top
        resultLabel.isSelectable = true
        saveButton.onPress = { [weak self] in self?.save() }

        let kindTitle = String(localized: "类型", bundle: bundle, comment: "模型服务的协议类型")
        kindControl.setAccessibilityLabel(kindTitle)
        let form = UDDialogStack.group([
            nameField,
            UDDialogStack.group([UDLabel(kindTitle, style: .label, color: UDNSColor.text2),
                                 UDDialogStack.row([kindControl, UDDialogStack.spacer()], spacing: 0)]),
            urlField,
            UDDialogStack.group([keyField, UDDialogStack.row([saveKeyButton, removeKeyButton, UDDialogStack.spacer(), testButton], spacing: 8), resultRow],
                                spacing: 8),
            UDDialogStack.row([UDDialogStack.spacer(), saveButton]),
        ], spacing: 14)
        form.translatesAutoresizingMaskIntoConstraints = false
        addSubview(form)
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: leadingAnchor), form.trailingAnchor.constraint(equalTo: trailingAnchor),
            form.topAnchor.constraint(equalTo: topAnchor), form.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        UDKeyLoop.connect([nameField, urlField, keyField, saveKeyButton, removeKeyButton, testButton, saveButton])
        observation = UDObservation { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("不从 nib 加载") }

    private func render() {
        let bundle = ModuleBundle.bundle
        nameField.text = model.draft.name
        nameField.errorMessage = model.draft.nameError
        kindControl.selection = model.draft.kind
        urlField.placeholder = model.draft.kind.defaultBaseURL
        urlField.text = model.draft.baseURL
        urlField.errorMessage = model.draft.baseURLError
        keyField.placeholder = model.hasSavedKey ? String(localized: "已保存（留空不改）", bundle: bundle) : String(localized: "粘贴 API Key", bundle: bundle)
        keyField.text = model.keyDraft
        keyField.errorMessage = model.keySaveError ?? model.keyLoadError
        saveKeyButton.isEnabled = model.canSaveKey
        removeKeyButton.isHidden = !model.hasSavedKey
        testButton.isLoading = model.testInFlight
        testButton.title = model.testInFlight ? String(localized: "测试中…", bundle: bundle) : String(localized: "测试连接", bundle: bundle)
        saveButton.isEnabled = model.draft.isValid
        showResult(model.testResult)
    }

    private func showResult(_ result: ProviderConnectionResult?) {
        resultRow.isHidden = result == nil
        resultSymbol.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let result else { return }
        let color = result.ok ? UDNSColor.success : UDNSColor.danger
        resultSymbol.addArrangedSubview(UDSymbolView(result.ok ? "checkmark.circle" : "exclamationmark.triangle", size: 12, color: color))
        resultLabel.text = result.message
        resultLabel.color = color
    }

    private func save() {
        guard model.draft.isValid else { return }
        onSave(model.draft)
        if model.canSaveKey { model.saveKey() }
    }
}
#endif
