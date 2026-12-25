import Foundation
import Observation

/// 让 AppKit / UIKit 代码跟着 `@Observable` 数据刷新，相当于 SwiftUI `body` 的自动重算。
///
/// `apply` 立刻执行一次，之后里面读到的任何 `@Observable` 属性变了就在下一轮主线程循环再执行一次；
/// 同一轮里改多次只重跑一次。持有返回的对象期间有效，释放或 `cancel()` 后停止：
///
/// ```swift
/// observation = UDObservation { [weak self] in
///     guard let self else { return }
///     saveButton.isEnabled = model.canSave
///     darkModeToggle.isOn = model.darkMode
/// }
/// ```
///
/// `apply` 被这个对象强引用，闭包里要 `[weak self]`。
@MainActor
public final class UDObservation {
    private var apply: (@MainActor () -> Void)?

    public init(_ apply: @escaping @MainActor () -> Void) {
        self.apply = apply
        run()
    }

    public func cancel() { apply = nil }

    private func run() {
        guard let apply else { return }
        withObservationTracking(apply) { [weak self] in
            // `onChange` 在写入之前触发，这里读到的还是旧值，所以推到下一轮再取。
            DispatchQueue.main.async { self?.run() }
        }
    }
}
