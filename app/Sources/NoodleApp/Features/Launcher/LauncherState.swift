import Foundation

/// What the launcher panel is doing, apart from any window so it can be tested.
struct LauncherState: Equatable {
    enum Screen: Equatable { case hidden, asking, streaming, error(String), noModel }
    private(set) var visible = false
    private(set) var isStreaming = false
    private var modelReady = true
    private var failure: String?

    var screen: Screen {
        if !visible { return .hidden }
        if isStreaming { return .streaming }
        if !modelReady { return .noModel }
        return failure.map(Screen.error) ?? .asking
    }

    mutating func show() { visible = true }

    mutating func hide() { visible = false }

    mutating func model(ready: Bool) { modelReady = ready }

    /// False when there is nothing to send or nowhere to send it.
    mutating func submit(_ prompt: String) -> Bool {
        guard visible, !isStreaming, modelReady,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        isStreaming = true
        failure = nil
        return true
    }

    mutating func finish(failure: String?) {
        guard isStreaming else { return }
        isStreaming = false
        self.failure = failure
    }

    mutating func clear() {
        isStreaming = false
        failure = nil
    }
}
