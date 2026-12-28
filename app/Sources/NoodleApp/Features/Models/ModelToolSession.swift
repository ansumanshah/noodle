import CryptoKit
import Foundation
import Observation
import NoodleModels

/// A write waiting for the user's answer.
struct ModelToolApproval: Identifiable, Equatable {
    enum Decision: Equatable { case once, always, deny }
    let id: String
    let path: String
    let folder: String
    let diff: String
    let creates: Bool
    /// Set when a tool server's tool waits instead of a write: its name. `path` is then the tool and `diff` its arguments.
    var server: String?
}

/// Runs the model's tool calls for one chat turn and keeps what the transcript shows: live cards, the pending
/// approval, expanded cards and undo for writes (kept beside the chat's data so it survives a restart).
@MainActor @Observable
final class ModelToolSession {
    /// What a turn may touch: the chat's folders, the folders whose writes are always allowed, and how to remember a new one.
    struct Context {
        var folders: [String] = []
        var alwaysWrite: [String] = []
        var allowAlways: @MainActor (String) -> Void = { _ in }
        /// The folder this turn works on; empty for a chat without one. Remembered answers belong to it.
        var place: String { folders.first ?? "" }
    }

    private(set) var live: [ModelToolCall] = []
    private(set) var pendingApproval: ModelToolApproval?
    var expanded: Set<String> = []
    /// What undo needs for one write call: the content it replaced (nil means the file was new and undo deletes it)
    /// and a hash of what it wrote, so undo can tell the file was edited since.
    struct UndoEntry: Codable { let path: String, previous: Data?, hash: String }

    /// Where entries persist, one `<call id>.json` each; nil keeps them in memory only (previews, tests).
    @ObservationIgnored var undoFolder: URL?
    @ObservationIgnored private(set) var undo: [String: UndoEntry] = [:]
    @ObservationIgnored private var decision: CheckedContinuation<ModelToolApproval.Decision, Never>?
    @ObservationIgnored var readPage: (URL) async throws -> (text: String, bytes: Int, image: Data?) = {
        let fetched = try await ModelWebPage.fetch($0, forModel: true, images: true)
        if fetched.image != nil { return ("", fetched.data.count, fetched.data) }
        let page = try ModelWebPage.document(html: fetched.data, url: $0, plain: fetched.plain)
        return (page.text, page.text.utf8.count, nil)
    }
    /// Whether the running model reads images; if not, an image result is described in words.
    @ObservationIgnored var acceptsImages = false
    /// Where a result image is saved for the transcript; nil (previews, tests) keeps it out of the chat's files.
    @ObservationIgnored var home: URL?
    /// Tools from tool servers, offered beside the built-in ones and in Agent mode. nil in tests and previews.
    @ObservationIgnored var servers: ToolServersStore?
    @ObservationIgnored var imageResult: Data?
    @ObservationIgnored private var queuedImages: [String] = []
    /// Agent mode: runs every call in its container instead of the built-in tools (`ChatAgentSession`).
    @ObservationIgnored var external: (@MainActor (ModelToolRequest) async throws -> (String, String))?

    /// Images the last calls returned, as data URLs for the model; empties the queue.
    func takeImages() -> [String] { defer { queuedImages = [] }; return queuedImages }

    var undoable: Set<String> {
        let saved = undoFolder.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
        return Set(undo.keys).union(saved.filter { $0.hasSuffix(".json") }.compactMap { String($0.dropLast(5)).removingPercentEncoding })
    }

    /// Tool call ids come from the model, so the file name is the id percent-encoded: no `/` or `.` survives, and it decodes back.
    static func undoFile(_ id: String, in folder: URL) -> URL {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? "invalid"
        return folder.appendingPathComponent(safe + ".json")
    }

    static func undoFolder(home: URL) -> URL { home.appendingPathComponent("models/tool-undo", isDirectory: true) }

    /// Deletes the persisted undo entries of these tool calls (a deleted chat).
    static func forgetUndo(_ ids: [String], home: URL) {
        for id in ids { try? FileManager.default.removeItem(at: undoFile(id, in: undoFolder(home: home))) }
    }

    private func entry(_ id: String) -> UndoEntry? {
        undo[id] ?? undoFolder.flatMap { try? Data(contentsOf: Self.undoFile(id, in: $0)) }
            .flatMap { try? JSONDecoder().decode(UndoEntry.self, from: $0) }
    }

    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    func begin() { live = []; expanded = []; queuedImages = [] }

    func toggle(_ id: String) { if expanded.remove(id) == nil { expanded.insert(id) } }

    func decide(_ answer: ModelToolApproval.Decision) {
        pendingApproval = nil
        decision?.resume(returning: answer)
        decision = nil
    }

    /// Restores the file a write replaced, or deletes the file it created. Returns the updated card.
    func undoWrite(_ call: ModelToolCall) -> ModelToolCall? {
        guard let entry = entry(call.id) else { return nil }
        undo[call.id] = nil
        if let folder = undoFolder { try? FileManager.default.removeItem(at: Self.undoFile(call.id, in: folder)) }
        var updated = call
        let name = (entry.path as NSString).lastPathComponent
        do {
            guard (try? Data(contentsOf: URL(fileURLWithPath: entry.path))).map(Self.hash) == entry.hash else {
                throw ModelToolError(String(localized: "\(name) changed after the write, so it was left as it is."))
            }
            if let previous = entry.previous { try ModelToolFiles.replace(entry.path, with: previous) } else {
                try FileManager.default.removeItem(atPath: entry.path)
            }
            updated.state = .undone
            updated.summary = String(localized: "Undid the write to \(name)")
        } catch {
            updated.detail = String(localized: "Could not undo: \(error.localizedDescription)")
        }
        if let index = live.firstIndex(where: { $0.id == call.id }) { live[index] = updated }
        return updated
    }

    /// Runs one call and returns what the model reads back. Failures become plain words for both the card and the model.
    func run(_ request: ModelToolRequest, context: Context) async -> String {
        var call = ModelToolCall(name: request.name, arguments: request.arguments, summary: Self.running(request))
        live.append(call)
        let index = live.count - 1
        do {
            imageResult = nil
            var (summary, text) = try await perform(request, id: call.id, context: context)
            if let data = imageResult {
                let jpeg = ModelChatAttachments.downscaledJPEG(data)
                guard jpeg != nil || !text.isEmpty else { throw ModelToolError(String(localized: "That image could not be read.")) }
                // Unreferenced if the turn fails before its message saves; the next launch sweeps it (ModelChatAttachments.sweep).
                call.image = home.flatMap { home in jpeg.flatMap { try? ModelChatAttachments.save($0, home: home) } }
                let note: String
                if let jpeg, acceptsImages {
                    queuedImages.append(ModelChatAttachments.dataURL(jpeg))
                    note = "The image follows in the next message."
                } else {
                    note = jpeg == nil ? "It came with an image that could not be read." : "This is an image, and the current model cannot see images."
                }
                // Tool servers often answer with words and a picture. The note comes first, so a long text cannot push it out.
                text = text.isEmpty ? note : note + "\n\n" + text
            }
            call.state = .done
            call.summary = summary
            call.detail = ModelTools.excerpt(text)
            live[index] = call
            return ModelTools.modelText(text)
        } catch let denied as Denied {
            call.state = .denied
            call.summary = denied.isTool ? String(localized: "Not allowed to use \(denied.name)") : String(localized: "Not allowed to write \(denied.name)")
            live[index] = call
            return denied.isTool ? "The user did not allow this tool call." : "The user did not allow this write."
        } catch {
            call.state = .failed
            call.summary = error.localizedDescription
            live[index] = call
            return "Error: " + error.localizedDescription
        }
    }

    struct Denied: Error { let name: String; var isTool = false }

    private static func running(_ request: ModelToolRequest) -> String {
        let target = (try? ModelTools.argument(request.name == "read_web_page" ? "url" : "path", in: request.arguments)) ?? ""
        let name = request.name == "read_web_page" ? (URL(string: target)?.host ?? target) : (target as NSString).lastPathComponent
        return switch request.name {
        case "read_web_page", "read_file": String(localized: "Reading \(name)…")
        case "list_folder": String(localized: "Listing \(name)…")
        case "write_file": String(localized: "Writing \(name)…")
        default: (try? ModelTools.argument("command", in: request.arguments)).map { String(localized: "Running \($0)…") }
            ?? String(localized: "Running \(request.name)…")
        }
    }

    private func perform(_ request: ModelToolRequest, id: String, context: Context) async throws -> (String, String) {
        if let found = servers?.tool(named: request.name) { return try await callServer(found.server, found.tool, request, id: id, context: context) }
        if let external { return try await external(request) }
        let arguments = request.arguments
        switch request.name {
        case "read_web_page":
            let address = try ModelTools.argument("url", in: arguments)
            guard let url = URL(string: address) else { throw ModelToolError(String(localized: "That is not a web address.")) }
            let page = try await readPage(url)
            imageResult = page.image
            return (String(localized: "Read \(url.host ?? address) · \(ModelTools.size(page.bytes))"), page.text)
        case "list_folder":
            let listing = try ModelToolFiles.list((try? ModelTools.argument("path", in: arguments)) ?? "", folders: context.folders)
            return (String(localized: "Listed \(listing.name) · \(listing.count) items"), listing.text)
        case "read_file":
            let path = try ModelTools.argument("path", in: arguments)
            if let image = try ModelToolFiles.image(path, folders: context.folders) {
                imageResult = image.data
                return (String(localized: "Read \(image.name) · \(ModelTools.size(image.data.count))"), "")
            }
            let file = try ModelToolFiles.read(path, folders: context.folders)
            return (String(localized: "Read \(file.name) · \(ModelTools.size(file.bytes))"), file.text)
        case "write_file":
            return try await write(try ModelTools.argument("path", in: arguments), try ModelTools.argument("content", in: arguments),
                                   id: id, context: context)
        default:
            throw ModelToolError(String(localized: "Noodle has no tool called \(request.name)."))
        }
    }

    private func write(_ path: String, _ content: String, id: String, context: Context) async throws -> (String, String) {
        let target = try ModelToolFiles.resolve(path, in: context.folders, creating: true)
        let data = Data(content.utf8)
        guard data.count <= ModelToolFiles.maximumFileBytes else { throw ModelToolError(String(localized: "That content is larger than 1 MB.")) }
        let exists = FileManager.default.fileExists(atPath: target.path)
        let previous = exists ? try ModelToolFiles.contents(of: target.path, folders: context.folders) : nil
        let name = (target.path as NSString).lastPathComponent
        let known = servers?.rules.answer(writing: target.path, in: target.folder)
        if known == .never { throw Denied(name: name) }
        // A chat's own "always" only counts without the shared list: the page has to show everything that is allowed.
        if known != .allow, servers != nil || !context.alwaysWrite.contains(target.folder) {
            let approval = ModelToolApproval(id: id, path: target.path, folder: target.folder,
                                             diff: ChatAgentPolicy.visibleLines(ModelToolFiles.diff(old: previous.map { String(decoding: $0, as: UTF8.self) }, new: content)),
                                             creates: !exists)
            switch await ask(approval) {
            case .deny: throw Denied(name: name)
            case .always: if let rules = servers?.rules { rules.set(.allow, .write, in: target.folder) } else { context.allowAlways(target.folder) }
            case .once: break
            }
            // The wait can be long: refuse if the file moved or changed meanwhile, so Undo restores what the user saw.
            let now = try ModelToolFiles.resolve(path, in: context.folders, creating: true)
            let current = exists ? try? ModelToolFiles.contents(of: now.path, folders: context.folders) : nil
            guard now.path == target.path, FileManager.default.fileExists(atPath: now.path) == exists, current == previous else {
                throw ModelToolError(String(localized: "\(name) changed while waiting for your answer, so nothing was written."))
            }
        }
        try ModelToolFiles.replace(target.path, with: data)
        let saved = UndoEntry(path: target.path, previous: previous, hash: Self.hash(data))
        undo[id] = saved
        // A previous file over the cap stays in memory only.
        if let folder = undoFolder, (previous?.count ?? 0) <= ModelToolFiles.maximumFileBytes, let json = try? JSONEncoder().encode(saved) {
            try? ModelChatPersistence.write(json, to: Self.undoFile(id, in: folder))
        }
        let summary = exists ? String(localized: "Wrote \(name) · \(ModelTools.size(data.count))")
            : String(localized: "Created \(name) · \(ModelTools.size(data.count))")
        return (summary, exists ? "Saved \(target.path)." : "Created \(target.path).")
    }

    /// Waits for Allow or Deny. Stopping the reply denies.
    func ask(_ approval: ModelToolApproval) async -> ModelToolApproval.Decision {
        decide(.deny)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: .deny); return }
                decision = continuation
                pendingApproval = approval
            }
        } onCancel: {
            Task { @MainActor in self.decide(.deny) }
        }
    }
}
