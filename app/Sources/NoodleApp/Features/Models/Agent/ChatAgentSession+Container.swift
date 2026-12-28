import Foundation

/// Starting, swapping and cancelling the container behind a session. `attempt` changes whenever something newer takes
/// over, and a step that finds another value after waiting stops without touching anything.
extension ChatAgentSession {
    func boot() async throws {
        guard let work = workspace?.work else { return }
        let current = attempt
        try await getTools()
        guard attempt == current else { return }
        phase = .starting
        let id = try await container.start(work: work, setup: setup, session: session)
        // Agent was turned off meanwhile: nothing else would remove this one.
        guard attempt == current else { try? await container.remove(id); return }
        containerID = id
        phase = .ready
    }

    /// Downloads the image when it is not on this Mac yet, and says so while it runs.
    private func getTools() async throws {
        let (toolchain, current) = (setup.toolchain, attempt)
        if try await !container.has(toolchain) {
            guard attempt == current else { return }
            downloading = toolchain
            defer { if attempt == current { downloading = nil } }
            try await container.download(toolchain)
        }
        installed.insert(toolchain)
    }

    /// Everything in `setup` is fixed when a container is made, so changing it swaps the container. Files in the copy
    /// stay. The download comes first, and the old container has to be gone before the new one starts: two must never
    /// share the copy. When the new one does not start, the old setup comes back.
    func change(_ edit: (inout ChatAgentSetup) -> Void) async {
        let old = setup
        var next = setup
        edit(&next)
        guard next != old, phase != .starting else { return }
        guard phase == .ready, let id = containerID else { setup = next; return }
        attempt = UUID()
        let current = attempt
        notice = nil
        (setup, beforeChange, phase) = (next, old, .starting)
        do {
            try await getTools()
            guard attempt == current else { return }
            beforeChange = nil
            try await container.remove(id)
        } catch {
            guard attempt == current else { return }
            (setup, beforeChange, phase) = (old, nil, .ready)
            notice = String(localized: "Agent’s container was not changed: \(error.localizedDescription)")
            return
        }
        guard attempt == current else { return }
        containerID = nil
        do { try await boot() } catch {
            guard attempt == current else { return }
            setup = old
            notice = String(localized: "Agent’s container was not changed: \(error.localizedDescription)")
            await reboot()
        }
    }

    /// Ends a download. During a swap the old container never stopped, so it simply goes on; before the first
    /// container there is nothing to keep. The engine may finish the download by itself, which makes the next try quick.
    func cancelDownload() async {
        guard downloading != nil else { return }
        guard let old = beforeChange, containerID != nil else { await end(); return }
        attempt = UUID()
        (setup, beforeChange, downloading, phase) = (old, nil, nil, .ready)
    }

    /// It failed before there was a copy, so the folder itself may be the reason.
    var needsAnotherFolder: Bool { if case .failed = phase { workspace == nil } else { false } }

    /// After a failure: a new container on the same copy, or the whole start again when there is no copy yet.
    func retry() async {
        guard case .failed = phase, let folder, let conversationID else { return }
        if workspace != nil { await reboot() } else {
            await start(folder: folder, conversation: conversationID, includeSecrets: includesSecrets)
        }
    }

    private func reboot() async {
        let current = attempt
        phase = .starting
        do { try await boot() } catch {
            guard attempt == current else { return }
            phase = .failed(String(localized: "Agent could not restart: \(error.localizedDescription)"))
        }
    }

    /// Which toolchains need no download, for the menu.
    func loadInstalled() async {
        for toolchain in ChatAgentToolchain.allCases where (try? await container.has(toolchain)) == true { installed.insert(toolchain) }
    }
}
