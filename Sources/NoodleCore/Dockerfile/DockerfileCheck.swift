import Foundation

/// Plain-language suggestions for a Dockerfile: smaller images, faster builds, safer defaults. Pure and offline.
/// When a rule cannot tell (variables, unusual forms), it says nothing.
public enum DockerfileCheck {
    /// `dockerignore` is the build folder's `.dockerignore`, nil when there is none.
    public static func run(_ text: String, dockerignore: String?) -> [DockerfileFinding] {
        let document = DockerfileDocument(text)
        let stages = document.stages
        guard !stages.isEmpty else { return [] }
        let context = Context(document: document, stages: stages, shipped: stages.shipped)
        let findings = baseRules(context) + layerRules(context) + packageRules(context) + runtimeRules(context)
            + ignoreRules(context, dockerignore: dockerignore)
        return findings.sorted { ($0.line ?? 0, $0.rule.rawValue) < ($1.line ?? 0, $1.rule.rawValue) }
    }

    struct Context {
        let document: DockerfileDocument
        let stages: [DockerfileStage]
        let shipped: Set<Int>

        var shippedInstructions: [DockerfileInstruction] {
            stages.filter { shipped.contains($0.index) }.flatMap(\.instructions)
        }

        /// A fix that rewrites one physical line, or nil when `transform` declines.
        func editing(_ line: Int, _ transform: (String) -> String?) -> DockerfileFix? {
            guard line >= 1, line <= document.lines.count, let edited = transform(document.lines[line - 1]),
                  edited != document.lines[line - 1] else { return nil }
            return DockerfileFix(lines: line...line, replacement: [edited])
        }

        /// The first physical line of `instruction` that contains `pattern`.
        func line(of pattern: String, in instruction: DockerfileInstruction) -> Int? {
            (instruction.line...instruction.endLine).first { document.lines[$0 - 1].contains(regex: pattern) }
        }
    }

    // MARK: - Base images

    static let slimFamilies = ["node", "python", "ruby", "debian"]
    static let debianCodenames: Set<String> = ["buster", "bullseye", "bookworm", "trixie"]

    static func baseRules(_ context: Context) -> [DockerfileFinding] {
        var findings: [DockerfileFinding] = []
        for stage in context.stages where stage.parent == nil && !stage.image.usesVariable {
            let image = stage.image
            guard image.reference.lowercased() != "scratch", !image.reference.isEmpty else { continue }
            let name = image.officialName ?? image.repository
            if image.digest == nil, image.tag == nil || image.tag == "latest" {
                findings.append(DockerfileFinding(.unpinnedBase, line: stage.from.line,
                    "Without a version, a later build can pull a different \(name) image; name one, for example \(name):<version>."))
            }
            guard stage.index == context.stages.count - 1, let family = image.officialName, slimFamilies.contains(family),
                  let tag = image.tag, image.digest == nil,
                  tag.contains(regex: #"^[0-9]+(\.[0-9]+)*$"#) || (family == "debian" && debianCodenames.contains(tag)) else { continue }
            // Advice only: slim images lack packages some apps load at run time.
            findings.append(DockerfileFinding(.largeBase, line: stage.from.line,
                "The full \(family) image carries compilers and docs the app rarely needs; \(family):\(tag)-slim is the same release at a fraction of the size."))
        }
        if context.stages.count == 1, let stage = context.stages.first, compiles(stage) {
            findings.append(DockerfileFinding(.singleStage, line: stage.from.line,
                "The compiler and build files ship in the image; build in one stage and copy only the result into a small runtime stage."))
        }
        return findings
    }

    static let compiledFamilies: Set<String> = ["golang", "rust", "maven", "gradle"]

    static func compiles(_ stage: DockerfileStage) -> Bool {
        if let family = stage.image.officialName, compiledFamilies.contains(family) { return true }
        if stage.image.repository.hasSuffix("dotnet/sdk") { return true }
        let build = #"\bgo build\b|\bcargo build\b|\bmvn\b.*\b(package|install)\b|\bgradlew?\b.*\b(build|assemble|bootJar|installDist)\b|\bdotnet publish\b"#
        return stage.runs.contains { $0.script.contains(regex: build) }
    }

    // MARK: - Runtime

    static func runtimeRules(_ context: Context) -> [DockerfileFinding] {
        guard let final = context.stages.last else { return [] }
        var findings: [DockerfileFinding] = []
        for instruction in final.instructions where ["CMD", "ENTRYPOINT"].contains(instruction.keyword) {
            let body = instruction.body.trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty, !body.hasPrefix("[") else { continue }
            findings.append(DockerfileFinding(.shellForm, line: instruction.line,
                "In this form the command runs under /bin/sh, so it misses stop signals and shuts down slowly; write it as a JSON list.",
                fix: execForm(instruction, context)))
        }
        if let user = effectiveUser(final, context.stages), isRoot(user.name), !runsNonRootByDefault(context.stages, final) {
            findings.append(DockerfileFinding(.runsAsRoot, line: user.line,
                "Anything that breaks into this container gets root inside it; add a USER line with an unprivileged account."))
        }
        return findings
    }

    /// Words a shell runs itself, which have no program for the JSON form to start.
    static let shellBuiltins: Set<String> = ["exec", "cd", ".", "source", "set", "export", "eval", "trap", "ulimit", "umask"]

    /// `CMD node server.js` becomes `CMD ["node", "server.js"]` only when nothing else changes: every word is plain,
    /// the first is a program, and no ENTRYPOINT in the file receives the command as arguments. ENTRYPOINT gets advice only.
    static func execForm(_ instruction: DockerfileInstruction, _ context: Context) -> DockerfileFix? {
        guard instruction.keyword == "CMD", instruction.line == instruction.endLine,
              !context.document.instructions.contains(where: { $0.keyword == "ENTRYPOINT" }) else { return nil }
        let words = instruction.body.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first, !shellBuiltins.contains(first),
              words.allSatisfy({ $0.contains(regex: #"^[A-Za-z0-9_./:@%+,-]+$"#) }) else { return nil }
        return context.editing(instruction.line) { line in
            let indent = line.prefix { $0.isWhitespace }
            let keyword = line.dropFirst(indent.count).prefix { !$0.isWhitespace }
            return "\(indent)\(keyword) [" + words.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
        }
    }

    /// The last USER in the stage or the stages it starts from; nil when it names a variable.
    static func effectiveUser(_ stage: DockerfileStage, _ stages: [DockerfileStage]) -> (name: String, line: Int)? {
        if let user = stage.instructions.last(where: { $0.keyword == "USER" }) {
            let name = user.body.trimmingCharacters(in: .whitespaces)
            return name.contains("$") ? nil : (name, user.line)
        }
        guard let parent = stage.parent else { return ("root", stage.from.line) }
        return effectiveUser(stages[parent], stages).map { ($0.name, stage.from.line) }
    }

    static func isRoot(_ user: String) -> Bool {
        let name = user.split(separator: ":").first.map(String.init) ?? user
        return name == "root" || name == "0"
    }

    /// Distroless `nonroot` images already run as an unprivileged user.
    static func runsNonRootByDefault(_ stages: [DockerfileStage], _ stage: DockerfileStage) -> Bool {
        var current: DockerfileStage? = stage
        while let next = current {
            if next.parent == nil { return next.image.tag?.contains("nonroot") == true }
            current = next.parent.map { stages[$0] }
        }
        return false
    }
}

extension String {
    func contains(regex pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
}
