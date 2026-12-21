import Carbon.HIToolbox
import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

@Suite struct LauncherShortcutTests {
    @Test func defaultIsControlOptionSpaceAndOn() throws {
        let defaults = try #require(UserDefaults(suiteName: "launcher-\(UUID().uuidString)"))
        let shortcut = LauncherShortcut.load(defaults)
        #expect(shortcut.enabled)
        #expect(shortcut.keyCode == UInt32(kVK_Space) && shortcut.modifiers == UInt32(controlKey | optionKey))
        #expect(shortcut.display == "⌃⌥Space")
    }

    @Test func theOldSwitchedOffShortcutStaysOff() throws {
        let defaults = try #require(UserDefaults(suiteName: "launcher-\(UUID().uuidString)"))
        defaults.set(false, forKey: "quickAskHotKey")
        #expect(!LauncherShortcut.load(defaults).enabled)
    }

    @Test func savedShortcutComesBackIncludingACommaKey() throws {
        let defaults = try #require(UserDefaults(suiteName: "launcher-\(UUID().uuidString)"))
        let saved = LauncherShortcut(enabled: false, keyCode: 43, modifiers: UInt32(cmdKey | shiftKey), keyName: ",")
        saved.save(defaults)
        #expect(LauncherShortcut.load(defaults) == saved)
    }

    @Test(arguments: ["", "1,49", "2,49,4096,Space", "1,x,4096,Space", "1,49,4096,"])
    func damagedValuesAreRejected(_ value: String) {
        #expect(LauncherShortcut(encoded: value) == nil)
    }
}

@Suite struct LauncherStateTests {
    private func shown() -> LauncherState {
        var state = LauncherState()
        state.show()
        return state
    }

    @Test func asksStreamsAndReturns() {
        var state = LauncherState()
        #expect(state.screen == .hidden)
        state.show()
        #expect(state.screen == .asking)
        let empty = state.submit("  ")
        #expect(!empty)
        let sent = state.submit("hi")
        #expect(sent && state.screen == .streaming)
        let again = state.submit("again")
        #expect(!again)
        state.finish(failure: nil)
        #expect(state.screen == .asking)
    }

    @Test func failureShowsUntilTheNextQuestion() {
        var state = shown()
        _ = state.submit("hi")
        state.finish(failure: "boom")
        #expect(state.screen == .error("boom"))
        _ = state.submit("hi")
        #expect(state.screen == .streaming)
    }

    @Test func noModelBlocksSending() {
        var state = shown()
        state.model(ready: false)
        #expect(state.screen == .noModel)
        let sent = state.submit("hi")
        #expect(!sent)
        state.model(ready: true)
        #expect(state.screen == .asking)
    }

    @Test func hidingKeepsTheReplyStreaming() {
        var state = shown()
        _ = state.submit("hi")
        state.hide()
        #expect(state.screen == .hidden && state.isStreaming)
        state.show()
        #expect(state.screen == .streaming)
    }
}

@MainActor @Suite struct LauncherModelTests {
    private func model(reply: String = "Four.") -> (LauncherModel, () -> [Int]) {
        final class Sizes { var values: [Int] = [] }
        let sizes = Sizes()
        let store = ModelsPageStore(demo: true, demoState: .installed)
        let model = LauncherModel(store: store) { messages, onText in
            sizes.values.append(messages.count)
            onText(reply)
        }
        model.state.show()
        return (model, { sizes.values })
    }

    @Test func followUpsCarryTheConversation() async {
        let (model, sizes) = model()
        model.input = "2 + 2?"
        await model.submit()
        model.input = "And doubled?"
        await model.submit()
        #expect(model.turns.map(\.content) == ["2 + 2?", "Four.", "And doubled?", "Four."])
        #expect(sizes() == [1, 3])
        model.clear()
        #expect(model.turns.isEmpty)
    }

    @Test func clearingDuringAReplyDiscardsIt() async {
        final class Box { weak var model: LauncherModel? }
        let box = Box()
        let model = LauncherModel(store: ModelsPageStore(demo: true, demoState: .installed)) { _, onText in
            onText("Old")
            box.model?.clear()
            onText(" answer")
        }
        box.model = model
        model.state.show()
        model.input = "2 + 2?"
        await model.submit()
        #expect(model.turns.isEmpty && model.response.text.isEmpty)
        #expect(model.state.screen == .asking)
    }

    @Test func relaunchDropsTheOpenLauncherFlag() {
        let args = Relaunch.arguments(from: ["Noodle", LauncherController.openArgument, "--demo"], menuBarOnly: true)
        #expect(args == ["--demo", "--menubar-only"])
    }

    @Test func openingInChatCopiesOnceAndThenAppends() async throws {
        let (model, _) = model()
        model.input = "2 + 2?"
        await model.submit()
        let first = try #require(model.export())
        model.input = "And doubled?"
        await model.submit()
        let second = try #require(model.export())
        #expect(first == second)
        #expect(model.store.chat.current?.messages.map(\.content) == ["2 + 2?", "Four.", "And doubled?", "Four."])
    }

    @Test func regenerateAsksTheSameQuestionAgain() async throws {
        let (model, sizes) = model()
        model.input = "2 + 2?"
        await model.submit()
        await model.act(.regenerate, on: try #require(model.turns.last))
        #expect(model.turns.map(\.content) == ["2 + 2?", "Four."])
        #expect(sizes() == [1, 1])
    }
}
