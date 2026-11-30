import Foundation
import Testing
@testable import NoodleApp

/// The sidebar card's Start and the chat picker default to a model that can load, follow the last Start,
/// and let go of a model once it is removed.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ModelDefaultSelectionTests {
    nonisolated private static let gib: Int64 = 1 << 30
    nonisolated private static func catalog(smallInstalled: Bool) -> String {
        // "big" sorts first and is too big for any Mac, so it reads tight once installed; "small" runs well everywhere.
        """
        [{"id":"big","name":"Big","bytes":\(400 * gib),"installed":true,"downloadable":true},
         {"id":"small","name":"Small","bytes":\(gib / 2),"installed":\(smallInstalled),"downloadable":true}]
        """
    }

    private func store(smallInstalled: Bool = true) async -> ModelsPageStore {
        let store = ModelsPageStore(demo: false)
        store.runCommand = { args, _ in
            CLI.Result(code: 0, output: args.contains("catalog") ? Self.catalog(smallInstalled: smallInstalled) : #"{"phase":"stopped"}"#)
        }
        await store.refresh()
        return store
    }

    @Test func defaultsToAnInstalledModelThatFits() async {
        #expect(await store().selectedModel?.id == "small")
    }

    @Test func startRemembersTheModelAndRemoveForgetsIt() async {
        let store = await store()
        await store.perform(.start("big"))
        #expect(store.selectedModelID == "big")
        await store.perform(.remove("big"))
        #expect(store.selectedModelID == nil)
        #expect(store.selectedModel?.id == "small")
    }

    @Test func removingAnotherModelKeepsTheChoice() async {
        let store = await store()
        store.selectedModelID = "big"
        await store.perform(.remove("small"))
        #expect(store.selectedModelID == "big")
    }
}
