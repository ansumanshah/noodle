import Foundation

extension ChatAgentSession {
    /// After a reply: stops every process first (a background loop must not change the copy while it is read), then
    /// lists what changed since the copy was made or since the last Apply.
    func endTurn() async {
        try? await killProcesses()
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
        let selected = changes.filter { !excluded.contains($0.path) }, leftOut = changes.filter { excluded.contains($0.path) }
        let (updated, result) = await Task.detached {
            var copy = workspace
            let result = copy.apply(selected, leftOut: leftOut)
            return (copy, result)
        }.value
        self.workspace = updated
        report = result
        await endTurn()
    }

    func toggleExcluded(_ path: String) {
        if excluded.remove(path) == nil { excluded.insert(path) }
    }

    /// Throws away the agent's changes: a fresh copy and a fresh container, with the same internet setting.
    func discard() async {
        guard let folder, let conversationID else { return }
        await start(folder: folder, conversation: conversationID, internet: internet, includeSecrets: includesSecrets)
    }

    /// A fresh copy that includes the secret-looking files left out of this one.
    func includeSecrets() async {
        guard let folder, let conversationID else { return }
        await start(folder: folder, conversation: conversationID, internet: internet, includeSecrets: true)
    }

    /// Stop: ends every process in the container at once (PID 1 survives), and denies a waiting step.
    func stop() {
        decide(false)
        Task { try? await killProcesses() }
    }

    func killProcesses() async throws {
        guard let id = containerID else { return }
        do { _ = try await container.exec(id, argv: ["kill", "-9", "-1"], timeout: 5) } catch let failure as HTTPFailure
            where failure.status == 404 || failure.status == 409 {
            // Gone or stopped: nothing is left running, which is what the caller needs.
        }
    }
}
