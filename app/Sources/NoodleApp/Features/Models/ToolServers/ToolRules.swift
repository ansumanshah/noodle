import Foundation
import NoodleCore
import Observation

/// One answer the person gave for good: what it is about, where it holds, and whether it is allowed, asked or refused.
struct ToolRule: Codable, Identifiable, Equatable, Sendable {
    enum Answer: String, Codable, CaseIterable, Sendable { case allow, ask, never }

    enum Action: Codable, Equatable, Sendable {
        /// One tool of one server. The id, not the name, so a new server with an old name starts with nothing allowed.
        case tool(server: UUID, name: String)
        /// A chat writing files in the folder itself.
        case write
        /// Agent writing files in its copy of the folder.
        case agentWrite
        /// A command Agent runs, by its first words: `npm test` also covers `npm test --watch`.
        case command([String])
    }

    /// Holds in every folder. A rule for the folder itself wins over it.
    static let everywhere = "*"

    var id = UUID()
    /// The folder the chat or agent works on; empty for chats without one.
    var folder: String
    var action: Action
    var answer = Answer.allow
}

extension ToolRule {
    /// Lists saved before answers could be anything but "allow" have none.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(UUID.self, forKey: .id), folder: try values.decode(String.self, forKey: .folder),
                  action: try values.decode(Action.self, forKey: .action), answer: try values.decodeIfPresent(Answer.self, forKey: .answer) ?? .allow)
    }
}

/// The remembered answers, in one file outside every project, so nothing a model or agent can change lets it allow itself more.
@MainActor @Observable
final class ToolRules {
    private(set) var rules: [ToolRule]
    /// The saved answers could not be read or written.
    var problem: String?
    /// A lost list may have had refusals in it, so everything is asked for as long as no new list was saved, and until the next launch.
    @ObservationIgnored private var lost = false
    @ObservationIgnored private let file: URL?

    init(home: URL?, rules: [ToolRule] = []) {
        file = home?.appendingPathComponent("models/tool-rules.json")
        self.rules = rules
        guard let file else { return }
        let aside = file.appendingPathExtension("unreadable")
        guard FileManager.default.fileExists(atPath: file.path) else {
            lost = FileManager.default.fileExists(atPath: aside.path)
            return
        }
        do { self.rules = try JSONDecoder().decode([ToolRule].self, from: Data(contentsOf: file)) } catch {
            lost = true
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: file, to: aside)
            problem = String(localized: "Your saved approvals could not be read, so Noodle asks about everything again. The old list is in \(aside.path).")
        }
    }

    /// What the person decided about this, or nil when they never did.
    func answer(_ action: ToolRule.Action, in folder: String) -> ToolRule.Answer? {
        let folder = ToolRule.key(folder)
        return rules.first { $0.folder == folder && $0.action == action }?.answer ?? (lost ? .ask : nil)
    }

    /// A chat writing `path` in a folder it shares. Refusing or asking for a folder also holds when the chat shares one above it.
    func answer(writing path: String, in folder: String) -> ToolRule.Answer? {
        let above = rules.filter { $0.action == .write && ToolRule.key(path).hasPrefix($0.folder + "/") }.map(\.answer)
        if above.contains(.never) { return .never }
        return above.contains(.ask) ? .ask : answer(.write, in: folder)
    }

    /// The same for a command. Never wins over every other answer, wherever its words appear in the line. An allowed command
    /// must be plain and start with exactly those words; the longest match decides between Allow and Ask.
    func answer(command: String, in folder: String) -> ToolRule.Answer? {
        let folder = ToolRule.key(folder), loose = ToolRule.looseWords(command)
        let here = rules.compactMap { rule -> (words: [String], answer: ToolRule.Answer)? in
            guard case .command(let words) = rule.action, !words.isEmpty, [folder, ToolRule.everywhere].contains(rule.folder) else { return nil }
            return (words, rule.answer)
        }
        func appears(_ answer: ToolRule.Answer, from start: Int) -> Bool {
            here.contains { one in
                let words = ToolRule.looseWords(one.words.joined(separator: " "))
                return one.answer == answer && loose.indices.dropFirst(start).contains { loose[$0...].starts(with: words) }
            }
        }
        if appears(.never, from: 0) { return .never }
        if let plain = ToolRule.plainWords(command), !appears(.ask, from: 1),
           let best = here.filter({ plain.starts(with: $0.words) }).max(by: { $0.words.count < $1.words.count }) { return best.answer }
        return appears(.ask, from: 0) || lost ? .ask : nil
    }

    func set(_ answer: ToolRule.Answer, _ action: ToolRule.Action, in folder: String) {
        let folder = ToolRule.key(folder)
        if let index = rules.firstIndex(where: { $0.folder == folder && $0.action == action }) { rules[index].answer = answer } else {
            rules.append(.init(folder: folder, action: action, answer: answer))
        }
        save()
    }

    func remove(where matches: (ToolRule) -> Bool) {
        rules.removeAll(where: matches)
        save()
    }

    private func save() {
        guard let file else { return }
        do { try ModelChatPersistence.write(JSONEncoder().encode(rules), to: file) } catch {
            problem = String(localized: "Your approvals could not be saved (\(error.localizedDescription)). They hold until Noodle quits.")
        }
    }
}

extension ToolRule {
    /// The words of a command that is one program and its arguments, with nothing a shell would act on. nil for anything else.
    static func plainWords(_ command: String) -> [String]? {
        guard command.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x20 && $0.value != 0x7F }),
              !command.contains(where: { "|<>;&`$\\\"'(){}!#".contains($0) }) else { return nil }
        let words = command.split(separator: " ").map(String.init)
        guard let program = words.first, !program.contains("=") else { return nil }
        return words
    }

    /// Every word in a command whatever joins them, programs without their folder: enough to notice `git push` inside a longer
    /// line. A determined model can still hide one; the container is what limits it.
    static func looseWords(_ command: String) -> [String] {
        command.split { $0.isWhitespace || "|<>;&`$\\\"'(){}".contains($0) }.map { ($0 as Substring).split(separator: "/").last.map(String.init) ?? String($0) }
    }

    /// One spelling for a folder, however it was reached.
    static func key(_ folder: String) -> String {
        folder.isEmpty || folder == everywhere ? folder : URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
    }

    /// Programs whose second word says what they do, so `npm test` can be allowed without allowing `npm publish`.
    private static let withSubcommands: Set<String> = [
        "npm", "pnpm", "yarn", "bun", "cargo", "go", "git", "make", "just", "swift", "dotnet", "mvn", "gradle", "pip", "uv", "poetry", "composer", "bundle", "mix", "deno", "zig", "apk",
    ]

    /// What "always" would mean for this command: its program and subcommand, or the whole command. nil when no rule could cover it.
    static func offered(for command: String) -> Action? {
        guard let words = plainWords(command) else { return nil }
        guard withSubcommands.contains(words[0]), words.count > 1,
              words[1].range(of: "^[a-z][a-z0-9:_-]*$", options: .regularExpression) != nil else { return .command(words) }
        // These start something else, named by the third word. Without a name, allowing them would allow anything.
        guard ["run", "run-script", "exec", "x", "dlx", "tool"].contains(words[1]) else { return .command(Array(words.prefix(2))) }
        guard words.count > 2, !words[2].hasPrefix("-") else { return nil }
        let isScript = words[1].hasPrefix("run") && ["npm", "pnpm", "yarn", "bun"].contains(words[0])
        return .command(isScript ? Array(words.prefix(3)) : words)
    }

    var isCommand: Bool { if case .command = action { true } else { false } }

    func title(_ server: (UUID) -> String?) -> String {
        switch action {
        case .tool(let id, let name): "\(server(id) ?? String(localized: "Removed tools")) · \(ToolServer.Tool(name: name, description: "", schema: "").shownName)"
        case .write: String(localized: "Write files in the folder")
        case .agentWrite: String(localized: "Agent: write files in its copy")
        case .command(let words): words.joined(separator: " ")
        }
    }

    var place: String {
        switch folder {
        case Self.everywhere: String(localized: "Every folder")
        case "": String(localized: "Chats without a folder")
        default: (folder as NSString).abbreviatingWithTildeInPath
        }
    }
}
