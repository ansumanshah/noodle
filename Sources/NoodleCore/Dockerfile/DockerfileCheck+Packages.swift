import Foundation

extension DockerfileCheck {
    static let aptInstall = #"\bapt(-get)?\s+(-\S+\s+)*install\b"#
    static let apkAdd = #"\bapk\s+(-\S+\s+)*add\b"#
    static let rpmInstall = #"\b(yum|dnf|microdnf)\s+(-\S+\s+)*install\b"#

    static func packageRules(_ context: Context) -> [DockerfileFinding] {
        var findings: [DockerfileFinding] = []
        for stage in context.stages {
            let shipped = context.shipped.contains(stage.index)
            var installed: Set<String> = []
            for (offset, run) in stage.runs.enumerated() {
                let script = run.script
                if let update = updateAlone(run, next: stage.runs.dropFirst(offset + 1).first, context) { findings.append(update) }
                guard shipped, !run.body.hasPrefix("[") else { continue }
                let systems = [("apt", aptInstall), ("apk", apkAdd), ("rpm", rpmInstall)].filter { script.contains(regex: $0.1) }
                for system in systems.map(\.0) where installed.contains(system) {
                    findings.append(DockerfileFinding(.splitInstall, line: run.line,
                        "Each RUN that installs packages adds its own layer and package lists; install them all in one RUN."))
                }
                installed.formUnion(systems.map(\.0))
                findings += cleanup(run, context)
            }
        }
        return findings
    }

    /// Package indexes and caches left in a layer, and apt's recommended extras.
    static func cleanup(_ run: DockerfileInstruction, _ context: Context) -> [DockerfileFinding] {
        let script = run.script
        let mountsCache = run.flags.contains { $0.contains("type=cache") }
        var findings: [DockerfileFinding] = []
        if script.contains(regex: aptInstall) {
            if !script.contains("--no-install-recommends"), !script.contains("Install-Recommends") {
                // Advice only: dropping recommends can remove packages the app needs, such as ca-certificates.
                findings.append(DockerfileFinding(.installRecommends, line: run.line,
                    "apt also installs every recommended package, which often doubles the size; "
                    + "--no-install-recommends installs only what you named, so check what the app needs."))
            }
            if !mountsCache, !script.contains("/var/lib/apt/lists") {
                let laterNeeds = laterInstall(after: run, context) { $0.contains(regex: aptInstall) && !$0.contains(regex: aptUpdate) }
                findings.append(DockerfileFinding(.packageCleanup, line: run.line,
                    "apt leaves its package lists in this layer, tens of megabytes; end the same RUN with rm -rf /var/lib/apt/lists/*.",
                    fix: laterNeeds ? nil : appending("rm -rf /var/lib/apt/lists/*", to: run, context)))
            }
        }
        if script.contains(regex: apkAdd), !script.contains("--no-cache"), !mountsCache {
            let laterNeeds = laterInstall(after: run, context) { $0.contains(regex: apkAdd) && !$0.contains("--no-cache") && !$0.contains("apk update") }
            let fix = laterNeeds ? nil : context.line(of: apkAdd, in: run).flatMap { line in
                context.editing(line) { text in
                    guard let range = text.range(of: apkAdd, options: .regularExpression) else { return nil }
                    return text.replacingCharacters(in: range.upperBound..<range.upperBound, with: " --no-cache")
                }
            }
            findings.append(DockerfileFinding(.packageCleanup, line: run.line,
                "apk keeps its package index in this layer; apk add --no-cache installs the same packages without it.", fix: fix))
        }
        if let match = script.range(of: rpmInstall, options: .regularExpression), !mountsCache, !script.contains("clean all") {
            let tool = script[match].prefix { !$0.isWhitespace }
            findings.append(DockerfileFinding(.packageCleanup, line: run.line,
                "\(tool) leaves its download cache in this layer; end the same RUN with \(tool) clean all.",
                fix: appending("\(tool) clean all", to: run, context)))
        }
        return findings
    }

    static let aptUpdate = #"\bapt(-get)?\s+(-\S+\s+)*update\b"#

    /// Whether a later RUN, in this stage or one built from it, relies on the package index this RUN's fix would remove.
    static func laterInstall(after run: DockerfileInstruction, _ context: Context, needsIndex: (String) -> Bool) -> Bool {
        let family = Set(context.stages.filter { stage in
            var current: DockerfileStage? = stage
            while let next = current {
                if next.index == run.stage { return true }
                current = next.parent.map { context.stages[$0] }
            }
            return false
        }.map(\.index))
        return context.document.instructions.contains { later in
            later.keyword == "RUN" && later.line > run.endLine && family.contains(later.stage)
                && needsIndex(later.script)
        }
    }

    /// Appends `&& command` to the last line of a shell-form RUN, unless a heredoc or a shell comment is in the way.
    static func appending(_ command: String, to run: DockerfileInstruction, _ context: Context) -> DockerfileFix? {
        guard run.heredocs.isEmpty, !run.body.hasPrefix("[") else { return nil }
        return context.editing(run.endLine) { line in
            guard !line.contains("#") else { return nil }
            var trimmed = Substring(line)
            while trimmed.last?.isWhitespace == true { trimmed = trimmed.dropLast() }
            return String(trimmed) + " && " + command
        }
    }

    /// `RUN apt-get update` alone is cached, so a later install can use stale lists.
    static func updateAlone(_ run: DockerfileInstruction, next: DockerfileInstruction?, _ context: Context) -> DockerfileFinding? {
        let update = run.body.trimmingCharacters(in: .whitespaces)
        guard run.heredocs.isEmpty, update.contains(regex: #"^apt(-get)? +(-\S+ +)*update( +-\S+)*$"#) else { return nil }
        var fix: DockerfileFix?
        // Merge into the next RUN only when nothing but blank or comment lines sits between them, neither has flags,
        // and the install cannot swallow a failed update with `||`.
        if run.line == run.endLine, run.flags.isEmpty, let next, next.flags.isEmpty, next.heredocs.isEmpty,
           next.script.contains(regex: aptInstall), !next.script.contains("||"),
           context.document.lines[run.line..<(next.line - 1)].allSatisfy({ line in
               let trimmed = line.trimmingCharacters(in: .whitespaces)
               return trimmed.isEmpty || trimmed.hasPrefix("#")
           }) {
            let first = context.document.lines[next.line - 1]
            let indent = first.prefix { $0.isWhitespace }
            let keyword = first.dropFirst(indent.count).prefix { !$0.isWhitespace }
            let rest = first.dropFirst(indent.count + keyword.count).drop { $0.isWhitespace }
            if keyword.uppercased() == "RUN", !rest.isEmpty, rest != "\\", !rest.hasPrefix("[") {
                let between = context.document.lines[run.line..<(next.line - 1)]
                fix = DockerfileFix(lines: run.line...next.line, replacement: Array(between) + ["\(indent)\(keyword) \(update) && \(rest)"])
            }
        }
        return DockerfileFinding(.updateAlone, line: run.line,
            "This step is cached on its own, so a later install can use stale package lists and fail; update in the same RUN as the install.",
            fix: fix)
    }

    // MARK: - .dockerignore

    static func ignoreRules(_ context: Context, dockerignore: String?) -> [DockerfileFinding] {
        // node_modules only when the build installs it; a Dockerfile that copies a prebuilt one needs it sent.
        let installsNode = context.document.instructions.contains { run in
            run.keyword == "RUN" && managers.contains { ["npm", "Yarn", "pnpm"].contains($0.name) && run.script.contains(regex: $0.pattern) }
        }
        let wanted = [".git"] + (installsNode ? ["node_modules"] : [])
        // Versioning from git history (setuptools-scm, hatch-vcs, git describe) needs .git, so it stays advice there.
        let readsGit = context.document.instructions.contains { $0.arguments.contains(regex: #"(?i)\bgit\b|\.git\b|scm"#) }
        func fix(_ names: [String]) -> DockerfileFix? {
            let safe = readsGit ? names.filter { $0 != ".git" } : names
            return safe.isEmpty ? nil : DockerfileFix(file: .dockerignore, lines: nil, replacement: safe)
        }
        guard let dockerignore else {
            return [DockerfileFinding(.dockerignore, line: nil,
                "This folder has no .dockerignore, so every build sends \(wanted.joined(separator: " and ")) to the builder and changes there rebuild layers.",
                fix: fix(wanted))]
        }
        let missing = wanted.filter { !ignores($0, in: dockerignore) }
        guard !missing.isEmpty else { return [] }
        return [DockerfileFinding(.dockerignore, line: nil,
            ".dockerignore lets \(missing.joined(separator: " and ")) into every build, which slows it and rebuilds layers when they change.",
            fix: fix(missing))]
    }

    /// Whether `name` at the top of the build folder is excluded. Later lines win, and `!` brings files back.
    static func ignores(_ name: String, in dockerignore: String) -> Bool {
        var ignored = false
        for raw in dockerignore.split(whereSeparator: \.isNewline) {
            var pattern = Substring(raw.trimmingCharacters(in: .whitespaces))
            guard !pattern.isEmpty, !pattern.hasPrefix("#") else { continue }
            let negated = pattern.hasPrefix("!")
            if negated { pattern = pattern.dropFirst() }
            for prefix in ["./", "/", "**/"] where pattern.hasPrefix(prefix) { pattern = pattern.dropFirst(prefix.count) }
            for suffix in ["/**", "/"] where pattern.hasSuffix(suffix) { pattern = pattern.dropLast(suffix.count) }
            if pattern == name || pattern == "*" || pattern == "**" { ignored = !negated }
        }
        return ignored
    }
}
