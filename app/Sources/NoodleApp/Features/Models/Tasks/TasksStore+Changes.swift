import Foundation
import NoodleAgent

// What a finished task changed: look at it, put it in the folder, take it back.
extension TasksStore {
    func changes(_ id: String) async -> TaskChanges? {
        let file = store.patchFile(id)
        return await Task.detached { (try? Data(contentsOf: file)).flatMap { $0.isEmpty ? nil : TaskChanges(patch: $0) } }.value
    }

    /// Copies what was shown into the folder. Nothing is committed.
    func apply(_ changes: TaskChanges, of id: String) async {
        let store = store
        do {
            try await Task.detached {
                _ = try store.apply(changes.patch, of: id)
            }.value
        } catch { problem = String(localized: "The changes could not be applied: \(error.localizedDescription)") }
        await refresh()
    }

    func undo(_ id: String) async {
        let store = store
        do {
            let staged = try await Task.detached { try store.undo(id) }.value
            if !staged.isEmpty { problem = String(localized: "Undone. You staged these files since, so git still has the task's changes in them: \(AgentEvent.printable(staged.joined(separator: ", ")))") }
        } catch { problem = String(localized: "The changes could not be undone: \(error.localizedDescription)") }
        await refresh()
    }

    func remove(_ id: String) async {
        let store = store
        problem = nil   // It was about this task or an older one. An interrupted task still has its whole copy of the folder.
        do { try await Task.detached { try store.remove(id) }.value } catch { problem = error.localizedDescription }
        await refresh()
    }
}
