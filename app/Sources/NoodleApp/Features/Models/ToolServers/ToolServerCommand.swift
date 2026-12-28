import Foundation

/// Splits and reads command lines the way a shell would, without running one.
enum ToolServerCommand {
    /// Words with quotes and backslashes resolved. Anything a shell would act on (`|`, `$(…)`, `;`) is refused.
    static func split(_ line: String) throws -> [String] {
        var words: [String] = [], word = "", started = false, quote: Character?
        var characters = line.makeIterator()
        while let c = characters.next() {
            switch (c, quote) {
            case _ where c == quote: quote = nil
            case ("\\", nil), ("\\", "\""?): if let next = characters.next() { word.append(next); started = true }
            case (_, _?): word.append(c)
            case ("\"", nil), ("'", nil): quote = c; started = true
            case (_, nil) where c.isWhitespace: if started { words.append(word); word = ""; started = false }
            case ("|", nil), (";", nil), ("&", nil), ("`", nil), (">", nil), ("<", nil):
                throw ToolServerProblem(String(localized: "Paste one command, without “\(String(c))”."))
            default: word.append(c); started = true
            }
        }
        guard quote == nil else { throw ToolServerProblem(String(localized: "A quote in that command is not closed.")) }
        return started ? words + [word] : words
    }

    static func join(_ words: [String]) -> String {
        words.map { word in
            !word.isEmpty && word.range(of: #"^[A-Za-z0-9_@%+=:,./~^\[\]-]+$"#, options: .regularExpression) != nil ? word
                : "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        }.joined(separator: " ")
    }

    /// Options of `npx` and `uvx` that take a value, so the value is not mistaken for the package.
    private static let valued: [ToolServer.Source: Set<String>] = [
        .npm: ["-c", "--call", "-w", "--workspace", "--registry"],
        .python: ["--with", "--python", "-p", "--index-url", "--index", "--extra-index-url"],
    ]

    /// The package a command runs: the one named by `--package`/`--from`, else the first word that is not an option.
    static func package(_ source: ToolServer.Source, _ words: [String]) -> String? {
        let naming = source == .npm ? ["-p", "--package"] : ["--from"]
        for (index, word) in words.enumerated() {
            if naming.contains(word) { return words.indices.contains(index + 1) ? words[index + 1] : nil }
            if let value = naming.first(where: { word.hasPrefix($0 + "=") }) { return String(word.dropFirst(value.count + 1)) }
            guard word.hasPrefix("-") else { break }
        }
        var index = 0
        while index < words.count, words[index].hasPrefix("-") { index += valued[source]?.contains(words[index]) == true ? 2 : 1 }
        return words.indices.contains(index) ? words[index] : nil
    }

    /// The words from the package on belong to the server; only the options before it are the launcher's. Drops the ones Noodle adds itself.
    static func withoutPrompts(_ source: ToolServer.Source, _ words: [String]) -> [String] {
        var kept: [String] = [], index = 0
        while index < words.count, words[index].hasPrefix("-") {
            let word = words[index]
            index += 1
            if ["-y", "--yes", "-q", "--quiet", "--"].contains(word) { continue }
            kept.append(word)
            if valued[source]?.contains(word) == true || ["-p", "--package", "--from"].contains(word), index < words.count {
                kept.append(words[index])
                index += 1
            }
        }
        return kept + words[index...]
    }

    /// A password or key written into the command itself: `--api-key x`, `postgres://me:secret@host`, a token by its known start.
    static func showsSecret(_ words: [String]) -> Bool {
        func matches(_ word: String, _ pattern: String) -> Bool { word.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        return words.enumerated().contains { index, word in
            matches(word, "://[^/\\s:@]*:[^/\\s@]+@") || matches(word, "^(sk-|ghp_|github_pat_|glpat-|xox[a-z]-|AKIA)")
                || matches(word, "^--?[a-z-]*(key|token|secret|password)=.")
                || (matches(word, "^--?[a-z-]*(key|token|secret|password)$") && words.indices.contains(index + 1) && !words[index + 1].hasPrefix("-"))
        }
    }

    /// Downloads the package and stops: it installs, then runs `true` instead of the server.
    static func download(_ server: ToolServer) -> [String]? {
        guard let package = package(server.source, server.command) else { return nil }
        switch server.source {
        case .image: return nil
        case .npm: return ["npx", "-y", "--package=\(package)", "--", "true"]
        case .python:
            // Options in front of the package (`--with`, `--python`) are part of what gets installed.
            let options = Array(server.command.prefix { $0 != package && $0 != "--from" && $0 != "--from=\(package)" })
            return ["uvx"] + options + ["--from", requirement(package), "true"]
        }
    }

    static func start(_ server: ToolServer) -> [String] {
        switch server.source {
        case .image: server.command
        case .npm: ["npx", "-y"] + server.command
        case .python: ["uvx"] + server.command.map { $0 == package(.python, server.command) ? requirement($0) : $0 }
        }
    }

    /// uv reads `name@latest` as "check again now", which has no network to do so. The volume already holds the newest.
    private static func requirement(_ package: String) -> String { package.hasSuffix("@latest") ? String(package.dropLast(7)) : package }
}

extension ToolServerImport {
    /// Reads `docker run` options that fit a tool server. One it does not know is refused by name, never dropped.
    static func docker(_ arguments: [String], _ environment: [String: String], _ name: String?) throws -> ToolServerDraft {
        var words = arguments, environment = environment, notes: [String] = []
        var name = name
        var server = ToolServer(name: "", image: "")
        while let word = words.first, word.hasPrefix("-") {
            words.removeFirst()
            var option = word, inline: String?
            if word.hasPrefix("--"), let equals = word.firstIndex(of: "=") {
                option = String(word[..<equals]); inline = String(word[word.index(after: equals)...])
            }
            func value() throws -> String {
                if let inline { return inline }
                guard !words.isEmpty else { throw ToolServerProblem(String(localized: "The option \(option) has no value.")) }
                return words.removeFirst()
            }
            switch option {
            case "-i", "--interactive", "--rm", "--init", "-it", "-ti", "-t", "--tty", "-d": continue
            case "--pull", "--platform", "--user", "-u", "--memory", "-m", "--cpus", "--add-host": _ = try value()
            case "--name": let given = try value(); name = name ?? given
            case "-e", "--env":
                let pair = pairs(try value())
                // `-e TOKEN` passes the value from outside: the JSON's `env`, or a value to fill in.
                for (key, value) in pair { environment[key] = value.isEmpty ? environment[key] ?? "" : value }
            case "--entrypoint": server.entrypoint = try value()
            case "--network", "--net": server.network = try value() == "none" ? .off : .internet
            case "-v", "--volume": try volume(try value(), &server, &notes)
            case "--mount": try mount(try value(), &server, &notes)
            default: throw ToolServerProblem(String(localized: "Noodle does not support the docker run option \(option) for tools."))
            }
        }
        guard let image = words.first else { throw ToolServerProblem(String(localized: "The docker run command does not name an image.")) }
        var draft = try Self.image(image, Array(words.dropFirst()), environment, name)
        (draft.server.entrypoint, draft.server.network, draft.server.mounts, draft.notes) = (server.entrypoint, server.network, server.mounts, notes)
        return draft
    }

    private static func volume(_ text: String, _ server: inout ToolServer, _ notes: inout [String]) throws {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts[1].hasPrefix("/") else { throw ToolServerProblem(String(localized: "“\(text)” is not a folder to share.")) }
        try share(parts[0], parts[1], writable: !(parts.count > 2 && parts[2].split(separator: ",").contains("ro")), &server, &notes)
    }

    private static func mount(_ text: String, _ server: inout ToolServer, _ notes: inout [String]) throws {
        var fields: [String: String] = [:]
        for part in text.split(separator: ",") { fields.merge(pairs(String(part))) { $1 } }
        guard let source = fields["src"] ?? fields["source"], let target = fields["dst"] ?? fields["target"] ?? fields["destination"] else {
            throw ToolServerProblem(String(localized: "“\(text)” is not a folder to share."))
        }
        try share(source, target, writable: fields["readonly"] == nil && fields["ro"] == nil, &server, &notes)
    }

    private static func share(_ source: String, _ target: String, writable: Bool, _ server: inout ToolServer, _ notes: inout [String]) throws {
        guard !source.hasSuffix("docker.sock") else {
            throw ToolServerProblem(String(localized: "This server asks for the Docker socket, which would let it control every container and folder. Noodle does not give tools that."))
        }
        if source.hasPrefix("/") || source.hasPrefix("~") || source.hasPrefix("$HOME") || source.hasPrefix(".") {
            addFolder(source.replacingOccurrences(of: "$HOME", with: "~"), target: target, to: &server, &notes)
            // Read-only like every other folder; the person turns writing on.
            if writable, server.mounts.last?.target == target {
                notes.append(String(localized: "The command asks to change files in \(source). It is read-only until you turn that on."))
            }
        } else {
            server.mounts.append(.init(source: source, target: target, writable: writable))
        }
    }
}
