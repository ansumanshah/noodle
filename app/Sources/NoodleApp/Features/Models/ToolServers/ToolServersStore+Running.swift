import AppKit
import Foundation

/// Starting, calling and stopping the servers.
extension ToolServersStore {
    /// Start, from the page: leaves a failure in `phase` with its reason.
    func start(_ id: UUID) async {
        guard !demo else { return }
        if (try? await connection(id)) != nil { scheduleStop(id) }
    }

    func stop(_ id: UUID) async {
        idleStops.removeValue(forKey: id)?.cancel()
        let (start, open) = (opening.removeValue(forKey: id), connections.removeValue(forKey: id))
        start?.cancel()
        phases[id] = .stopped
        await open?.close()
        // A start that was under way removes its own container; waiting keeps the next one from meeting it.
        _ = await start?.result
    }

    /// Runs one tool. Starts the server when needed.
    func call(_ id: UUID, _ tool: String, arguments: String) async throws -> MCPToolResult {
        idleStops.removeValue(forKey: id)?.cancel()
        calls[id, default: 0] += 1
        defer {
            calls[id, default: 1] -= 1
            if calls[id] == 0 { scheduleStop(id) }
        }
        do {
            var result = try await connection(id).call(tool, arguments: arguments, timeout: .seconds(120))
            result.text = hiding(id, result.text)
            return result
        } catch let problem as ToolServerProblem { throw ToolServerProblem(hiding(id, String(problem.message.prefix(2_000)))) }
    }

    private func scheduleStop(_ id: UUID) {
        idleStops[id]?.cancel()
        guard calls[id, default: 0] == 0, connections[id] != nil else { return }
        idleStops[id] = Task { [weak self, idle] in
            try? await Task.sleep(for: idle, tolerance: .seconds(10))
            if !Task.isCancelled { await self?.stop(id) }
        }
    }

    /// The open connection, or one shared attempt to make it.
    private func connection(_ id: UUID) async throws -> MCPConnection {
        if let open = connections[id] { return open }
        if let running = opening[id] { return try await running.value }
        let task = Task { try await open(id) }
        opening[id] = task
        defer { if opening[id] == task { opening[id] = nil } }
        do { return try await task.value } catch {
            if opening[id] == task {
                showPrinted(id)
                phases[id] = .failed(hiding(id, String(Self.reason(error, log: logs[id] ?? []).prefix(2_000))))
            }
            throw error
        }
    }

    private func open(_ id: UUID) async throws -> MCPConnection {
        guard let server = server(id) else { throw ToolServerProblem(String(localized: "These tools were removed.")) }
        logs[id] = []
        let values = secrets.load(id)
        self.values[id] = values
        let lines = LineQueue(limit: Self.maximumLogLines) { [weak self] in self?.showPrinted(id) }
        printed[id] = lines
        if let missing = server.variables.first(where: { values[$0]?.isEmpty != false }) {
            throw ToolServerProblem(String(localized: "It needs a value for \(missing). Choose Edit to fill it in."))
        }
        watchQuit()
        // Someone may have cleaned up its image or its packages since.
        var ready = server.downloaded
        if ready { ready = try await runner.isDownloaded(server) }
        if !ready {
            phases[id] = .downloading(String(localized: "Downloading…"))
            try await runner.download(server) { step in Task { @MainActor in self.note(id, step) } }
            try Task.checkCancellation()
            change(id) { $0.downloaded = true }
        }
        try Task.checkCancellation()
        phases[id] = .starting
        let pipe = try await runner.start(server, values: values) { lines.add($0) }
        let made = MCPConnection(pipe, onToolsChanged: { Task { @MainActor in await self.refresh(id) } },
                                 onEnd: { Task { @MainActor in await self.dropEnded(id) } })
        do {
            try await made.open(version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0", timeout: .seconds(60))
            let tools = try await made.tools()
            try Task.checkCancellation()
            change(id) { $0.tools = tools }
        } catch {
            await made.close()
            throw error
        }
        connections[id] = made
        phases[id] = .running
        // It may have died between its last answer and here, when there was nothing to drop yet.
        await dropEnded(id)
        return made
    }

    private func refresh(_ id: UUID) async {
        guard let open = connections[id], let tools = try? await open.tools(), connections[id] === open, server(id)?.tools != tools else { return }
        change(id) { $0.tools = tools }
    }

    /// The server went away on its own, or someone removed its container.
    private func dropEnded(_ id: UUID) async {
        guard let open = connections[id], await open.isEnded, connections[id] === open else { return }
        connections[id] = nil
        idleStops.removeValue(forKey: id)?.cancel()
        phases[id] = .stopped
    }

    private func note(_ id: UUID, _ step: String) {
        if case .downloading = phase(id) { phases[id] = .downloading(step) }
        printed[id]?.add(step)
    }

    /// Moves what a server printed since the last look to the page.
    private func showPrinted(_ id: UUID) {
        guard server(id) != nil, let lines = printed[id]?.take(), !lines.isEmpty else { return }
        logs[id] = ((logs[id] ?? []) + lines.map { hiding(id, ChatAgentPolicy.visible($0)) }).suffix(Self.maximumLogLines)
    }

    /// Servers sometimes print or answer with their own settings. A value from the Keychain never reaches the screen or a chat that way.
    private func hiding(_ id: UUID, _ text: String) -> String {
        let secrets = (values[id] ?? [:]).values.flatMap { $0.split(whereSeparator: \.isNewline).map(String.init) + [$0] }.filter { $0.count >= 6 }
        return secrets.sorted { $0.count > $1.count }.reduce(text) { $0.replacingOccurrences(of: $1, with: "••••••") }
    }

    /// The error, and what the server printed last when it died without a word on the wire.
    private static func reason(_ error: Error, log: [String]) -> String {
        let text = error.localizedDescription
        guard text == String(localized: "The server stopped."), !log.isEmpty else { return text }
        return text + "\n" + log.suffix(5).joined(separator: "\n")
    }

    /// Quitting: the containers end when their input closes; removing them first also covers servers that ignore that.
    private func watchQuit() {
        guard quitObserver == nil else { return }
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let running = self.servers.filter { self.connections[$0.id] != nil || self.opening[$0.id] != nil }
                guard !running.isEmpty else { return }
                let runner = self.runner, done = DispatchSemaphore(value: 0)
                Task.detached {
                    await withTaskGroup(of: Void.self) { group in for one in running { group.addTask { await runner.removeContainers(one) } } }
                    done.signal()
                }
                _ = done.wait(timeout: .now() + 3)
            }
        }
    }
}
