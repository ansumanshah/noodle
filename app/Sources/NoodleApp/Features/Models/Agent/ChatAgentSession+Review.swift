import Foundation

extension ChatAgentSession {
    /// After a reply: stops every process first (a background loop must not change the copy while it is read), then
    /// lists what changed since the copy was made or since the last Apply.
    func endTurn() async {
        try? await killProcesses()
        await listChanges()
    }

    private func listChanges() async {
        guard let workspace else { return }
        do {
            changes = try await Task.detached { try workspace.changes() }.value
            changesUnknown = false
        } catch {
            changes = []
            changesUnknown = true
            notice = String(localized: "Could not list what the agent changed, so there is nothing to apply (\(error.localizedDescription)).")
        }
        excluded.formIntersection(changes.map(\.path))
    }

    /// Copies the changes the person kept into their folder. Processes are stopped first, for the same reason.
    func apply() async {
        do { try await killProcesses() } catch {
            // A process that may still write would make Apply copy a half-written folder.
            notice = String(localized: "Could not stop the agent’s processes, so nothing was applied (\(error.localizedDescription)).")
            return
        }
        guard let workspace else { return }
        let session = session
        let selected = changes.filter { !excluded.contains($0.path) }, leftOut = changes.filter { excluded.contains($0.path) }
        let done = await changeFolder {
            var copy = workspace
            let result = copy.apply(selected, leftOut: leftOut)
            copy.undo.prune()
            return (copy, result)
        }
        guard let (updated, result) = done else { return }
        await loadApplied()
        // Agent was turned off or started over meanwhile: this copy is gone, and the Apply is in the list of applied changes.
        guard session == self.session, self.workspace != nil else { return }
        self.workspace = updated
        report = result
        await endTurn()
    }

    /// Takes an Apply back, or applies it again. Works with Agent off, from another chat and after a restart.
    func restore(_ id: UUID, undo: Bool) async {
        let (store, trash) = (self.undo, trash)
        guard let (result, record) = await changeFolder({ (store.restore(id, undo: undo, trash: trash), store.load(id)) }) else { return }
        report = result
        if let record { workspace?.follow(record, paths: result.applied, undo: undo) }
        await loadApplied()
        await listChanges()
    }

    func toggleExcluded(_ path: String) {
        if excluded.remove(path) == nil { excluded.insert(path) }
    }

    /// Throws away the agent's changes: a fresh copy and a fresh container, with the same internet setting.
    func discard() async {
        guard let folder, let conversationID else { return }
        await start(folder: folder, conversation: conversationID, internet: setup.internet, includeSecrets: includesSecrets)
    }

    /// A fresh copy that includes the secret-looking files left out of this one.
    func includeSecrets() async {
        guard let folder, let conversationID else { return }
        await start(folder: folder, conversation: conversationID, internet: setup.internet, includeSecrets: true)
    }

    /// Stop: ends every process in the container at once (PID 1 survives), and denies a waiting step. Through the shell,
    /// because the Node and Python images have no `kill` program.
    func stop() {
        decide(false)
        Task { try? await killProcesses() }
    }

    func killProcesses() async throws {
        guard let id = containerID else { return }
        do { _ = try await container.exec(id, argv: ["sh", "-c", "kill -9 -1"], timeout: 5) } catch let failure as HTTPFailure
            where failure.status == 404 || failure.status == 409 {
            // Gone or stopped: nothing is left running, which is what the caller needs.
        }
    }
}
