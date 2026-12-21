import Foundation

extension DockerfileCheck {
    struct Manager {
        let pattern: String
        let name: String
        /// Set when the command installs dependencies from manifest files that can be copied first.
        let manifests: String?
        /// Where the manager keeps downloads, for a cache mount.
        let cache: String?
        /// A cache mount here changes nothing but download time, so it is offered as a fix.
        let safeMount: Bool
    }

    static let managers: [Manager] = [
        Manager(pattern: #"\bnpm (ci|install|i)\b"#, name: "npm", manifests: "package.json and package-lock.json",
                cache: "/root/.npm", safeMount: true),
        Manager(pattern: #"\byarn( install)?\s*($|&&|;|--)"#, name: "Yarn", manifests: "package.json and yarn.lock",
                cache: "/usr/local/share/.cache/yarn", safeMount: true),
        Manager(pattern: #"\bpnpm (install|i)\b"#, name: "pnpm", manifests: "package.json and pnpm-lock.yaml",
                cache: "/root/.local/share/pnpm/store", safeMount: false),
        Manager(pattern: #"\bpip3? install\b"#, name: "pip", manifests: "requirements.txt", cache: "/root/.cache/pip", safeMount: true),
        Manager(pattern: #"\buv (sync|pip install)\b"#, name: "uv", manifests: "pyproject.toml and uv.lock",
                cache: "/root/.cache/uv", safeMount: false),
        Manager(pattern: #"\bpoetry install\b"#, name: "Poetry", manifests: "pyproject.toml and poetry.lock",
                cache: "/root/.cache/pypoetry", safeMount: false),
        Manager(pattern: #"\bbundle install\b"#, name: "Bundler", manifests: "Gemfile and Gemfile.lock", cache: nil, safeMount: false),
        Manager(pattern: #"\bcomposer install\b"#, name: "Composer", manifests: "composer.json and composer.lock", cache: nil, safeMount: false),
        Manager(pattern: #"\bgo mod download\b"#, name: "Go", manifests: "go.mod and go.sum", cache: "/go/pkg/mod", safeMount: false),
        Manager(pattern: #"\bgo build\b"#, name: "Go", manifests: nil, cache: "/root/.cache/go-build", safeMount: false),
        Manager(pattern: #"\bcargo fetch\b"#, name: "Cargo", manifests: "Cargo.toml and Cargo.lock",
                cache: "/usr/local/cargo/registry", safeMount: false),
        Manager(pattern: #"\bcargo build\b"#, name: "Cargo", manifests: nil, cache: "/usr/local/cargo/registry", safeMount: false),
    ]

    static func layerRules(_ context: Context) -> [DockerfileFinding] {
        var findings: [DockerfileFinding] = []
        for stage in context.stages {
            if let copy = stage.instructions.first(where: copiesWholeFolder),
               let install = stage.runs.first(where: { $0.line > copy.line && manager(installing: $0) != nil }),
               let manager = manager(installing: install), let manifests = manager.manifests {
                findings.append(DockerfileFinding(.copyBeforeInstall, line: copy.line,
                    "Copying the whole folder first means any code change reinstalls every \(manager.name) package; copy \(manifests) first, install, then copy the rest."))
            }
            for run in stage.runs { if let finding = cacheMount(run, context) { findings.append(finding) } }
        }
        for instruction in context.document.instructions where instruction.stage >= 0 {
            switch instruction.keyword {
            case "ADD": if let finding = addInsteadOfCopy(instruction, context) { findings.append(finding) }
            case "ARG", "ENV":
                if let name = secretName(instruction) {
                    findings.append(DockerfileFinding(.secretInBuild, line: instruction.line,
                        "\(name) is saved in the image history, where anyone with the image can read it; pass it with RUN --mount=type=secret instead."))
                }
            default: break
            }
        }
        return findings
    }

    static func manager(installing run: DockerfileInstruction) -> Manager? {
        managers.first { $0.manifests != nil && run.script.contains(regex: $0.pattern) }
    }

    /// `COPY . .` or `ADD . /app`: the whole build folder.
    static func copiesWholeFolder(_ instruction: DockerfileInstruction) -> Bool {
        guard ["COPY", "ADD"].contains(instruction.keyword), instruction.heredocs.isEmpty,
              !instruction.flags.contains(where: { $0.hasPrefix("--from") }) else { return false }
        let words = instruction.body.split(whereSeparator: \.isWhitespace)
        return words.count >= 2 && words.dropLast().contains { $0 == "." || $0 == "./" }
    }

    static func cacheMount(_ run: DockerfileInstruction, _ context: Context) -> DockerfileFinding? {
        guard !run.flags.contains(where: { $0.contains("type=cache") }),
              let manager = managers.first(where: { $0.cache != nil && run.script.contains(regex: $0.pattern) }),
              let cache = manager.cache else { return nil }
        // pip told not to cache on purpose.
        if manager.name == "pip", run.script.contains("--no-cache-dir") { return nil }
        let mount = "--mount=type=cache,target=\(cache)"
        var fix: DockerfileFix?
        // The cache paths are root's, so after a USER line a mount there would do nothing.
        if manager.safeMount, let user = userBefore(run, context), isRoot(user) {
            fix = context.editing(run.line) { line in
                let indent = line.prefix { $0.isWhitespace }
                let keyword = line.dropFirst(indent.count).prefix { !$0.isWhitespace }
                guard keyword.uppercased() == "RUN" else { return nil }
                return "\(indent)\(keyword) \(mount)" + line.dropFirst(indent.count + keyword.count)
            }
        }
        return DockerfileFinding(.cacheMount, line: run.line,
            "Each rebuild downloads the \(manager.name) packages again; RUN \(mount) keeps them between builds.", fix: fix)
    }

    /// The user a RUN runs as, or nil when a variable decides it.
    static func userBefore(_ run: DockerfileInstruction, _ context: Context) -> String? {
        guard run.stage >= 0 else { return nil }
        let stage = context.stages[run.stage]
        if let user = stage.instructions.last(where: { $0.keyword == "USER" && $0.line < run.line }) {
            let name = user.body.trimmingCharacters(in: .whitespaces)
            return name.contains("$") ? nil : name
        }
        guard let parent = stage.parent else { return "root" }
        return effectiveUser(context.stages[parent], context.stages)?.name
    }

    static let archiveSuffixes = [".tar", ".tar.gz", ".tgz", ".tar.bz2", ".tbz2", ".tar.xz", ".txz", ".tar.zst", ".gz", ".bz2", ".xz"]

    static func addInsteadOfCopy(_ add: DockerfileInstruction, _ context: Context) -> DockerfileFinding? {
        guard add.heredocs.isEmpty, !add.body.hasPrefix("["),
              !add.flags.contains(where: { $0.hasPrefix("--checksum") || $0.hasPrefix("--keep-git-dir") || $0.hasPrefix("--unpack") }) else { return nil }
        let words = add.body.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
        guard words.count >= 2 else { return nil }
        let unsure = words.dropLast().contains { source in
            source.contains("://") || source.hasPrefix("git@") || source.contains("$")
                || archiveSuffixes.contains { source.hasSuffix($0) }
        }
        guard !unsure else { return nil }
        // ADD unpacks a local tar by its content, whatever its name, so the swap is offered only for folders and
        // files whose extension says what they are.
        let plain = words.dropLast().allSatisfy { $0 == "." || $0.hasSuffix("/") || !($0 as NSString).pathExtension.isEmpty }
        var fix: DockerfileFix?
        if plain {
            fix = context.editing(add.line) { line in
                let indent = line.prefix { $0.isWhitespace }
                let keyword = line.dropFirst(indent.count).prefix { !$0.isWhitespace }
                guard keyword.uppercased() == "ADD" else { return nil }
                return "\(indent)\(keyword == "add" ? "copy" : "COPY")" + line.dropFirst(indent.count + keyword.count)
            }
        }
        return DockerfileFinding(.addInsteadOfCopy, line: add.line,
            "ADD also unpacks archives and downloads URLs; COPY does only what this line needs, so it is clearer and safer.", fix: fix)
    }

    /// The first ARG or ENV name that reads like a credential, such as NPM_TOKEN or DB_PASSWORD.
    static func secretName(_ instruction: DockerfileInstruction) -> String? {
        let body = instruction.body
        var names: [String] = []
        if instruction.keyword == "ARG" {
            names = body.split(whereSeparator: \.isWhitespace).map { String($0.prefix { $0 != "=" }) }
        } else if let first = body.split(whereSeparator: \.isWhitespace).first, !first.contains("=") {
            names = [String(first)]   // legacy `ENV KEY value`
        } else if let pattern = try? NSRegularExpression(pattern: #"(?:^|\s)([A-Za-z_][A-Za-z0-9_]*)="#) {
            let text = body as NSString
            names = pattern.matches(in: body, range: NSRange(location: 0, length: text.length)).map { text.substring(with: $0.range(at: 1)) }
        }
        return names.first(where: isSecretName)
    }

    static func isSecretName(_ name: String) -> Bool {
        let parts = name.uppercased().split(separator: "_").map(String.init)
        guard let last = parts.last else { return false }
        if ["PASSWORD", "PASSWD", "SECRET", "TOKEN", "CREDENTIALS", "APIKEY"].contains(last) { return true }
        guard parts.count >= 2, last == "KEY" else { return false }
        return ["API", "PRIVATE", "ACCESS", "SECRET"].contains(parts[parts.count - 2])
    }
}
