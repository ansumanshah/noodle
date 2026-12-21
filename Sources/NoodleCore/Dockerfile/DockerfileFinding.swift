import Foundation

public enum DockerfileRule: String, Sendable, CaseIterable, Codable {
    case unpinnedBase = "unpinned-base"
    case largeBase = "large-base"
    case copyBeforeInstall = "copy-before-install"
    case packageCleanup = "package-cleanup"
    case installRecommends = "install-recommends"
    case splitInstall = "split-install"
    case updateAlone = "update-alone"
    case dockerignore = "dockerignore"
    case singleStage = "single-stage"
    case cacheMount = "cache-mount"
    case runsAsRoot = "runs-as-root"
    case addInsteadOfCopy = "add-instead-of-copy"
    case secretInBuild = "secret-in-build"
    case shellForm = "shell-form"

    public var title: String {
        switch self {
        case .unpinnedBase: "Base image has no version"
        case .largeBase: "Smaller base image available"
        case .copyBeforeInstall: "Code copied before dependencies install"
        case .packageCleanup: "Package files left in the image"
        case .installRecommends: "Extra recommended packages installed"
        case .splitInstall: "Packages installed in several steps"
        case .updateAlone: "Package list update in its own step"
        case .dockerignore: "Build sends files it does not need"
        case .singleStage: "Build tools ship in the image"
        case .cacheMount: "Downloads repeat on every build"
        case .runsAsRoot: "Container runs as root"
        case .addInsteadOfCopy: "ADD where COPY does the job"
        case .secretInBuild: "Secret stored in the image"
        case .shellForm: "Command runs through a shell"
        }
    }
}

/// A change to one file, shown as a diff before it is written.
public struct DockerfileFix: Sendable, Equatable {
    public enum File: String, Sendable, Equatable { case dockerfile, dockerignore }
    public let file: File
    /// 1-based physical lines replaced. Nil appends to the end, creating the file when it is missing.
    public let lines: ClosedRange<Int>?
    public let replacement: [String]

    public init(file: File = .dockerfile, lines: ClosedRange<Int>?, replacement: [String]) {
        self.file = file
        self.lines = lines
        self.replacement = replacement
    }

    /// The lines this fix takes out of `text`.
    public func removed(from text: String) -> [String] {
        guard let lines else { return [] }
        let all = DockerfileDocument(text).lines
        guard lines.lowerBound >= 1, lines.upperBound <= all.count else { return [] }
        return Array(all[(lines.lowerBound - 1)...(lines.upperBound - 1)])
    }

    /// `text` with the fix applied, or nil when the lines no longer exist. Keeps CRLF endings and a final newline.
    public func apply(to text: String) -> String? {
        var all = text.isEmpty ? [] : text.components(separatedBy: "\n")
        guard let lines else {
            if all.last == "" { all.removeLast() }
            return (all + replacement + [""]).joined(separator: "\n")
        }
        // The empty piece after a final newline is not a line.
        let count = all.last == "" ? all.count - 1 : all.count
        guard lines.lowerBound >= 1, lines.upperBound <= count else { return nil }
        let range = (lines.lowerBound - 1)...(lines.upperBound - 1)
        let crlf = all[range.lowerBound].hasSuffix("\r")
        all.replaceSubrange(range, with: crlf ? replacement.map { $0 + "\r" } : replacement)
        return all.joined(separator: "\n")
    }
}

public struct DockerfileFinding: Sendable, Equatable, Identifiable {
    public let rule: DockerfileRule
    /// 1-based line in the Dockerfile; nil when the finding is about the build folder.
    public let line: Int?
    /// One sentence: what costs size, time or safety, and what to do instead.
    public let reason: String
    public let fix: DockerfileFix?

    public init(_ rule: DockerfileRule, line: Int?, _ reason: String, fix: DockerfileFix? = nil) {
        self.rule = rule
        self.line = line
        self.reason = reason
        self.fix = fix
    }

    public var id: String { "\(rule.rawValue):\(line ?? 0)" }
}
