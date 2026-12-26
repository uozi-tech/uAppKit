#if os(macOS)
import AppKit
import UDesignKit
import XCTest
@testable import AgentProviders

/// AppKit 版模型服务表单：校验、换类型带出地址、Key 的保存与移除；窄了不溢出。
@MainActor
final class ProviderEditorFormViewTests: XCTestCase {
    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func settle() async { for _ in 0..<5 { await Task.yield(); try? await Task.sleep(for: .milliseconds(5)) } }

    func testFormFollowsModelAndSaves() async throws {
        let model = ProviderEditorModel(draft: ProviderDraft(name: ""), secrets: InMemoryProviderSecretStore())
        var saved: [ProviderDraft] = []
        let form = ProviderEditorFormView(model: model) { saved.append($0) }
        form.frame = NSRect(x: 0, y: 0, width: 300, height: 460)
        form.layoutSubtreeIfNeeded()
        let fields = all(UDTextFieldView.self, in: form)
        func button(_ index: Int) -> UDButtonView { all(UDButtonView.self, in: form)[index] }
        let save = try XCTUnwrap(all(UDButtonView.self, in: form).last)
        XCTAssertNotNil(fields[0].errorMessage)
        XCTAssertFalse(save.isEnabled)
        for view in all(UDButtonView.self, in: form) where !view.isHidden {
            XCTAssertTrue(form.bounds.insetBy(dx: -1, dy: -1).contains(view.convert(view.bounds, to: form)), "\(view.title) 溢出")
        }

        model.draft.name = "Mine"
        model.draft.setKind(.openai)
        await settle()
        XCTAssertNil(fields[0].errorMessage)
        XCTAssertEqual(fields[1].text, model.draft.baseURL)
        XCTAssertTrue(save.isEnabled)

        fields[2].onChange?("sk-1")
        await settle()
        XCTAssertTrue(button(0).isEnabled)
        save.performClick(nil)
        XCTAssertEqual(saved.map(\.name), ["Mine"])
        XCTAssertTrue(model.hasSavedKey, "没单独保存的 Key 应随「保存」一起存")
        await settle()
        XCTAssertFalse(button(1).isHidden)
        button(1).performClick(nil)
        XCTAssertFalse(model.hasSavedKey)
    }
}
#endif
