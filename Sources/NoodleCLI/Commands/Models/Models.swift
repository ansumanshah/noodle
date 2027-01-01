import Foundation
import NoodleCore
import NoodleModels

/// `noodle model parallel [N|--reset]`: shows or saves how many requests a model serves at once.
private func modelParallel(_ args: [String], root: URL) throws -> String {
    guard let value = args.first else { return ModelParallelSetting.saved(root: root).map(String.init) ?? "default" }
    let reset = value == "--reset"
    try ModelParallelSetting.set(reset ? nil : ModelParallelSetting.parse(value), root: root)
    return (reset ? "Parallel requests reset to the engine default." : "Parallel requests saved as \(value).")
        + " It applies to llama.cpp and MLX models, the next time a model starts."
}

private var modelUsage: String { CommandTable.groupHelp("model") }

private func modelPin(_ id: String, pin: Bool, store: ModelStore) throws {
    guard store.list(includeCatalog: false).contains(where: { $0.id == id }) else {
        throw CLIError("model \(id) is not installed. Check 'noodle model list'.")
    }
    guard ModelPinSetting.isPinned(id, root: paths.root) != pin else {
        return out(pin ? "\(id) is already pinned." : "\(id) is not pinned.")
    }
    try ModelPinSetting.set(id, pinned: pin, root: paths.root)
    // Like the keep-alive, the idle policy is a launch argument. On mlx-serve it covers every model in that server.
    out((pin ? "Pinned \(id). It never idle-unloads." : "Unpinned \(id). It idle-unloads again.")
        + " Applies the next time the model starts.")
}

/// `noodle model cache [--clear]`: the size of the prompts saved on disk, or deletes them.
private func modelCache(clear: Bool, store: ModelStore, runner: ModelRunner) throws -> String {
    guard clear else {
        let bytes = ModelPromptCache.directories(in: store.directory).reduce(Int64(0)) { $0 + StorageUsage.allocatedBytes(of: $1, linkedOnce: true) }
        return bytes == 0 ? "No saved prompts" : "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) of saved prompts"
    }
    return try store.withLock("operation") {
        try store.withLock("launch") {
            // A session without a process is one that is starting. A server saves its open chats when it stops.
            guard runner.readSession() == nil else { throw CLIError("Stop the model first: noodle model stop") }
            try ModelPromptCache.clear(in: store.directory)
            return "Saved prompts deleted"
        }
    }
}

private func printModelJSON(_ value: some Encodable) { out(jsonLine(encoding: value)) }

private func modelList(_ args: [String], store: ModelStore) {
    let entries = store.list(includeCatalog: args[0] == "catalog").map(store.withContextCost)
    if args.contains("--json") {
        printModelJSON(entries)
        return
    }
    for entry in entries {
        out("\(entry.id)\t\(fmtBytes(entry.bytes))\t\(entry.unsupported.map { "unsupported: \($0)" } ?? (entry.installed ? "installed" : "available"))\t\(entry.license?.name ?? "-")")
    }
}

private func modelStatus(_ args: [String], runner: ModelRunner) {
    let status = runner.status()
    if args.count == 2 {
        printModelJSON(status)
        return
    }
    out("\(status.phase.rawValue) \(status.model ?? "") \((status.namedBaseURL ?? status.baseURL)?.absoluteString ?? "")"
        .trimmingCharacters(in: .whitespaces))
    if let note = ModelHTTPS.info(session: runner.liveSession(), root: paths.root)?.httpsNote { out("HTTPS network address is off: \(note)") }
    if status.pinned == true { out("Pinned: stays loaded; the memory guard unloads it only at critical pressure.") }
    if let note = status.memoryNote { out("Note: \(note)") }
    if let tokens = status.contextTokens, let full = status.fullContextTokens {
        out("Note: using a smaller context (\(tokens) tokens instead of \(full)), because memory was short.")
    }
    if let need = status.allOnGPUBytes {
        let free = ModelMemoryWatchdog.availableMemory()
        out("Note: part of this model runs on the CPU, which is slower. " + (free >= need
            ? "There is room for all of it on the GPU now: stop the model and start it again."
            : "Free \(ByteCountFormatter.string(fromByteCount: Int64(need - free), countStyle: .memory)) more, then stop it and start it again, to run it all on the GPU."))
    }
    if let note = status.lastCrash, ModelMemoryWatchdog.isStopMessage(note) {
        out("Note: " + (note.split(separator: "\n").first.map(String.init) ?? note))
    } else if status.lastCrash != nil || (status.restarts ?? 0) > 0 {
        out("Note: the model runtime crashed (restarted \(status.restarts ?? 0) time(s)). See 'noodle model logs'.")
        for line in (status.lastCrash ?? "").split(separator: "\n").suffix(5) { out("  \(line)") }
    }
}

private func modelEndpoint(_ args: [String], runner: ModelRunner) throws {
    let endpoint = try runner.endpoint()
    let https = ModelHTTPS.info(session: runner.liveSession(), root: paths.root)
    if args.count == 2 {
        printModelJSON(ModelHTTPS.Merged(base: endpoint, https: https))
        return
    }
    out("Model: \(endpoint.model)\nOpenAI base URL: \((endpoint.namedBaseURL ?? endpoint.baseURL).absoluteString)")
    if let url = endpoint.workloadBaseURL { out("Workload base URL: \(url.absoluteString)") }
    out("API key: \(endpoint.apiKey)")
    if ModelNetworkSetting.enabled(root: paths.root),
       let address = ModelNetworkAddress.current(port: endpoint.baseURL.port ?? ModelBinding.defaultPort) {
        out("Network base URL: \(address.name)" + (address.ip.map { "\nNetwork base URL (by address): \($0)" } ?? ""))
        for line in https?.lines ?? [] { out(line) }
    }
}

/// `noodle model location [PATH|--reset]`.
private func modelLocation(_ args: [String]) throws {
    switch args.count {
    case 1:
        out(ModelLocation.weights(root: paths.root).path)
    case 2 where args[1] == "--reset":
        try ModelLocation.set(nil, root: paths.root)
        try? ModelRunner(store: modelStore()).refreshModels()
        out("Models install in \(ModelLocation.weights(root: paths.root).path)")
    default:
        guard !args[1].hasPrefix("-") else { throw CLIError.usage("unknown option \(args[1])\n" + modelUsage) }
        try ModelLocation.set(URL(fileURLWithPath: (args[1] as NSString).expandingTildeInPath, isDirectory: true), root: paths.root)
        try? ModelRunner(store: modelStore()).refreshModels()
        out("Models install in \(ModelLocation.weights(root: paths.root).path). Models already installed stay in their old folder.")
    }
}

private func modelKey(_ args: [String], store: ModelStore, runner: ModelRunner) throws {
    guard args.count == 2 else {
        out(try ModelAPIKey.current(in: store.directory))
        return
    }
    // Inside the lock, like the restart: the saved key and the one the server takes never differ while something else holds it.
    let restarted = try store.withLock("operation") {
        let before = try ModelAPIKey.current(in: store.directory)
        try ModelAPIKey.rotate(in: store.directory)
        do { return try runner.restart() } catch {
            // The old server still runs and takes only the old key.
            if runner.liveSession() != nil { try? ModelAPIKey.restore(before, in: store.directory) }
            throw error
        }
    }
    out(restarted ? "New key saved. The model server restarted to use it; the old key no longer works."
                  : "New key saved. It applies the next time a model starts; the old key no longer works.")
}

private func modelNetwork(_ args: [String], store: ModelStore, runner: ModelRunner) throws {
    if args.count == 2, args[1] == "on" || args[1] == "off" {
        let on = args[1] == "on"
        let restarted = try store.withLock("operation") {
            let before = ModelNetworkSetting.enabled(root: paths.root)
            try ModelNetworkSetting.set(on, root: paths.root)
            do { return try runner.restart() } catch {
                // Turning on failed: the next start must not open up by surprise. Turning off always stays off.
                if on { try? ModelNetworkSetting.set(before, root: paths.root) }
                guard !on, runner.liveSession() != nil else { throw error }
                throw CLIError("\(error.localizedDescription). Other devices can still connect until the model stops: noodle model stop")
            }
        }
        // The server already refuses other devices here, so Tailscale being closed is only worth a note.
        if !on { do { try ModelTailscale(root: paths.root).turnOff() } catch { err("\(error)") } }
        out("Other devices \(on ? "can now" : "can no longer") use your models" + (on ? " with your key (noodle model key)." : ".")
            + (restarted ? " The model server restarted." : " It applies the next time a model starts."))
        return
    }
    let on = ModelNetworkSetting.enabled(root: paths.root)
    let port = runner.status().baseURL?.port ?? ModelBinding.defaultPort
    let address = on ? ModelNetworkAddress.current(port: port) : nil
    let https = on ? ModelHTTPS.info(session: runner.liveSession(), root: paths.root) : nil
    if args.count == 2 {
        printModelJSON(ModelHTTPS.Merged(base: ModelNetworkAddress.Report(enabled: on, url: address?.name, ipURL: address?.ip), https: https))
    } else if on {
        out("on \(address?.name ?? "")")
        for line in https?.lines ?? [] { out(line) }
    } else { out("off") }
}

private func modelTailscale(on: Bool, store: ModelStore, runner: ModelRunner) throws {
    let tailscale = ModelTailscale(root: paths.root)
    guard on else {
        try store.withLock("operation") { try tailscale.turnOff() }
        return out("Your models are no longer shared through Tailscale.")
    }
    guard ModelNetworkSetting.enabled(root: paths.root) else { throw CLIError("network access is off. Run 'noodle model network on' first") }
    // The lock keeps the server, and so its relay, running until the entry is made.
    let url = try store.withLock("operation") { () -> String in
        guard let session = runner.liveSession() else { throw CLIError("start a model first, then try again") }
        guard let port = session.httpsPort else { throw CLIError("the HTTPS address is off: \(session.httpsNote ?? "restart the model")") }
        try tailscale.publish(httpsPort: port)
        return tailscale.baseURL(httpsPort: port) ?? ""
    }
    ModelTailscale.openPage(url)
    out("Devices on your Tailscale network can use your models with your key (noodle model key): \(url)")
}

private func modelLogs(_ runner: ModelRunner) throws {
    guard FileManager.default.fileExists(atPath: runner.log.path) else {
        throw CLIError("there is no model server log yet")
    }
    let result = run("/usr/bin/tail", ["-n", "80", runner.log.path])
    guard result.code == 0 else { throw CLIError(result.out) }
    out(result.out)
}

func cmdModel(_ args: [String]) {
    let store = modelStore()
    let runner = ModelRunner(store: store)
    do {
        switch args {
        case [], ["help"], ["--help"], ["-h"]:
            out(modelUsage)
        case ["list"], ["list", "--json"], ["catalog"], ["catalog", "--json"]:
            modelList(args, store: store)
        case ["status"], ["status", "--json"]:
            modelStatus(args, runner: runner)
        case ["endpoint"], ["endpoint", "--json"]:
            try modelEndpoint(args, runner: runner)
        case ["_restart"]:
            guard try store.withLock("operation", { try runner.restart() }) else { throw CLIError("No model is running.") }
        case ["stop"]:
            try stopModelRunnerIfPresent(allModels: false)
            out("Model stopped")
        case _ where args.first == "location" && args.count <= 2:
            try modelLocation(args)
        case _ where args.count == 2 && (args[0] == "pin" || args[0] == "unpin"):
            try modelPin(args[1], pin: args[0] == "pin", store: store)
        case _ where args.first == "keep-alive" && args.count <= 2:
            out(try modelKeepAliveCommand(args.count == 2 ? args[1] : nil))
        case _ where args.first == "parallel" && args.count <= 2:
            out(try modelParallel(Array(args.dropFirst()), root: paths.root))
        case _ where args.first == "splash":
            if let text = try modelSplash(Array(args.dropFirst()), store: store, root: paths.root, report: emitModelPullProgress) { out(text) }
        case ["key"], ["key", "--rotate"]:
            try modelKey(args, store: store, runner: runner)
        case ["network"], ["network", "--json"], ["network", "on"], ["network", "off"]:
            try modelNetwork(args, store: store, runner: runner)
        case ["network", "tailscale", "on"], ["network", "tailscale", "off"]:
            try modelTailscale(on: args[2] == "on", store: store, runner: runner)
        case _ where args.first == "profile":
            try cmdModelProfile(Array(args.dropFirst()), store: store)
        case ["cache"], ["cache", "--clear"]:
            out(try modelCache(clear: args.count == 2, store: store, runner: runner))
        case ["logs"]:
            try modelLogs(runner)
        default:
            guard args.count >= 2 else { die(modelUsage, code: 2) }
            try modelIDCommand(args, store: store, runner: runner)
        }
    } catch {
        die(error.localizedDescription, code: exitCode(for: error))
    }
}

private func commandModelID(_ args: [String]) throws -> String {
    guard ["pull", "run", "serve", "rm", "_compare-start", "_compare-stop"].contains(args[0]) else { return args[1] }
    if args[1].hasPrefix("-") { throw CLIError.usage("unknown option \(args[1])\n" + modelUsage) }
    guard args[1].hasPrefix("hf.co/") else { return args[1] }
    do { return try LocalModelHuggingFace.Reference(args[1]).id } catch { throw CLIError.usage(error.localizedDescription) }
}

/// The commands that name a model or file: pull, run, import, rm, serve and the internal launch.
private func modelIDCommand(_ args: [String], store: ModelStore, runner: ModelRunner) throws {
    let id = try commandModelID(args)
    switch args[0] {
    case "pull" where args.count == 2:
        try store.withLock("operation") {
            try store.pull(id)
            try? runner.refreshModels()
        }
        out("Installed \(id)")
    case "pull" where args.count == 3 && args[2] == "--progress-json":
        try store.withLock("operation") {
            try store.pull(id, report: emitModelPullProgress)
            try? runner.refreshModels()
        }
    case "run":
        let (remaining, keepAlive) = try modelKeepAliveOptions(Array(args.dropFirst(2)))
        guard remaining.count <= 1 else { throw CLIError.usage(modelUsage) }
        // A prompt may start with "-" ("-5 + 3"); only a long option is rejected.
        if let flag = remaining.first, flag.hasPrefix("--") { throw CLIError.usage("unknown option \(flag)\n" + modelUsage) }
        try runner.ensureRunning(id, keepAlive: keepAlive)
        try modelChat(runner, model: id, prompt: remaining.first)
    case "import" where args.count == 3:
        let file = URL(fileURLWithPath: (args[1] as NSString).expandingTildeInPath)
        try store.withLock("operation") {
            try store.importWeights(file, as: args[2])
            try? runner.refreshModels()
        }
        out("Installed \(args[2])")
    case "rm" where args.count == 2:
        let companion = (try? store.path(for: id)).flatMap(ModelSplash.companion(forModelAt:))
        try store.withLock("operation") { try runner.remove(id) }
        if let companion { try? store.withLock("splash") { try store.removeSplashCompanion(companion) } }
        out("Removed \(id)")
    case "serve":
        let (options, chosen) = try modelMinContextOption(Array(args.dropFirst(2)))
        let (remaining, keepAlive) = try modelKeepAliveOptions(options)
        let binding = try ModelBinding(arguments: remaining[...])
        let status = try store.withLock("operation") {
            try runner.serve(id, host: binding.host, port: binding.port, keepAlive: keepAlive, keeping: chosen)
        }
        out("Serving \(id) at \((status.namedBaseURL ?? status.baseURL)?.absoluteString ?? "")")
    case "_compare-start" where args.count == 2:
        // Check and launch under the same lock. A comparison never takes over an existing server.
        let sessionID = try store.withLock("operation") {
            guard runner.liveSession() == nil else { throw CLIError("Stop the running model before comparing.") }
            let binding = try ModelBinding(arguments: [])
            _ = try runner.serve(id, host: binding.host, port: binding.port)
            guard let session = runner.liveSession(), session.model == id else { throw CLIError("The model stopped.") }
            return session.id
        }
        out(sessionID)
    case "_compare-stop" where args.count == 3:
        try store.withLock("operation") {
            guard let session = runner.liveSession(), session.id == args[2], session.model == id else { return }
            guard !runner.otherModelLoaded(than: id) else { throw CLIError("The server is in use. Stop it when you’re done.") }
            try runner.stop(onlyID: session.id)
        }
    case "_smaller-context":
        let (rest, chosen) = try modelMinContextOption(Array(args.dropFirst(2)))
        guard rest.isEmpty else { throw CLIError.usage(modelUsage) }
        _ = try store.withLock("operation") { try runner.stepContextDown(id, keeping: chosen) }
    case "_exec" where args.count == 2:
        try runner.launch(id)
    default:
        die(modelUsage, code: 2)
    }
}

private func modelKeepAliveCommand(_ value: String?) throws -> String {
    switch value {
    case nil:
        return ModelKeepAliveSetting.savedText(root: paths.root) ?? "5m"
    case "--reset":
        try ModelKeepAliveSetting.set(nil, root: paths.root)
        return "Keep-alive reset to 5m. It applies the next time a model starts."
    case let value?:
        _ = try modelKeepAlive(value)
        try ModelKeepAliveSetting.set(value, root: paths.root)
        return "Keep-alive saved as \(value). It applies the next time a model starts."
    }
}

private func emitModelPullProgress(_ progress: LocalModelPullProgress) {
    guard var line = try? JSONEncoder().encode(progress) else { return }
    line.append(10)
    FileHandle.standardOutput.write(line)
}

/// `--min-context TOKENS`: a context size the person chose, which memory shortage must not reduce.
func modelMinContextOption(_ arguments: [String]) throws -> ([String], Int?) {
    guard let index = arguments.firstIndex(of: "--min-context") else { return (arguments, nil) }
    guard index + 1 < arguments.count, let tokens = Int(arguments[index + 1]), tokens > 0 else {
        throw CLIError.usage("--min-context needs a number of tokens, for example 16384")
    }
    var rest = arguments
    rest.removeSubrange(index...(index + 1))
    guard !rest.contains("--min-context") else { throw CLIError.usage("--min-context may only be specified once") }
    return (rest, tokens)
}

private func modelKeepAliveOptions(_ arguments: [String]) throws -> ([String], LocalModelKeepAlive?) {
    var remaining: [String] = []
    var duration: String?
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        if argument == "--keep-alive" || argument.hasPrefix("--keep-alive=") {
            guard duration == nil else { throw CLIError.usage("--keep-alive may only be specified once") }
            if argument == "--keep-alive" {
                index += 1
                guard index < arguments.count else { throw CLIError.usage("--keep-alive needs a duration, for example 5m") }
                duration = arguments[index]
            } else { duration = String(argument.dropFirst("--keep-alive=".count)) }
        } else { remaining.append(argument) }
        index += 1
    }
    return (remaining, try (duration ?? env["NOODLE_MODEL_KEEP_ALIVE"]).map(modelKeepAlive))
}

private func modelKeepAlive(_ text: String) throws -> LocalModelKeepAlive {
    do { return try LocalModelKeepAlive(text) } catch { throw CLIError.usage(error.localizedDescription) }
}

private func modelChat(_ runner: ModelRunner, model: String, prompt: String?) throws {
    if let prompt {
        out(try runner.chat([.init(role: .user, content: prompt)], model: model))
        return
    }
    var messages: [LocalModelChat.Message] = []
    err("Chatting with \(model). Use /reset to clear the chat or /exit to leave it.")
    while true {
        if isatty(STDIN_FILENO) != 0 {
            FileHandle.standardOutput.write(Data("> ".utf8))
        }
        guard let line = readLine(), line != "/exit" else { return }
        if line == "/reset" {
            messages.removeAll()
            continue
        }
        guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
        let next = messages + [.init(role: .user, content: line)]
        do {
            let answer = try runner.chat(next, model: model)
            out(answer)
            messages = next + [.init(role: .assistant, content: answer)]
        } catch {
            err(error.localizedDescription)
        }
    }
}

func modelStore() -> ModelStore {
    ModelStore(directory: paths.root.appendingPathComponent("models", isDirectory: true), customWeights: ModelLocation.custom(root: paths.root))
}

func stopModelRunnerIfPresent(allModels: Bool = true) throws {
    let store = modelStore()
    guard FileManager.default.fileExists(atPath: store.directory.path) else { return }
    try store.withLock("operation") { try ModelRunner(store: store).stop(allModels: allModels) }
}
