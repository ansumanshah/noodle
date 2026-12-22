import Foundation
import NoodleCore

/// Changes in a run's patch that deserve a second look before `apply`: new symlinks, files that become
/// executable, hidden or direction-changing characters in added lines, and files that tools on the Mac
/// execute or trust (hooks, editor tasks, CI, direnv, package scripts, agent settings).
public enum AgentPatchReview {
    static let riskyPrefixes = [".claude/", ".codex/", ".cursor/", ".vscode/", ".idea/", ".github/workflows/", ".husky/", ".githooks/"]
    static let riskyNames = [".envrc", ".mcp.json", "hk.pkl", ".pre-commit-config.yaml", "lefthook.yml", ".lefthook.yml", "agents.md", "claude.md",
                             "package.json", "tasks.json"]

    public struct Finding: Sendable, Equatable {
        public let path: String
        public let reason: String
    }

    public static func findings(in patch: String) -> [Finding] {
        var out: [Finding] = []
        var current: String?
        func add(_ path: String, _ reason: String) {
            if !out.contains(Finding(path: path, reason: reason)) { out.append(Finding(path: path, reason: reason)) }
        }
        // By byte: Swift reads CR LF, or a plus sign and a combining mark, as one character, which would hide a header
        // or an added line from a check on characters.
        var inHunk = false
        for line in patch.utf8.split(separator: 0x0A, omittingEmptySubsequences: false) {
            func starts(_ prefix: String) -> Bool { line.starts(with: prefix.utf8) }
            if starts("diff --git ") {
                inHunk = false
                guard let path = newPath(of: Substring(line)) else {
                    let header = String(Substring(line))
                    current = header
                    add(header, "file name could not be read")
                    continue
                }
                current = path
                let folded = DiskName.folded(path)
                // A nested `.vscode/` counts too.
                if riskyPrefixes.contains(where: { folded.hasPrefix($0) || folded.contains("/" + $0) })
                    || riskyNames.contains((folded as NSString).lastPathComponent) {
                    add(path, "runs or configures tools on your Mac")
                }
                if path.unicodeScalars.contains(where: isHidden) { add(path, "name has invisible or direction-changing characters") }
            } else if let path = current {
                if inHunk {
                    if starts("+"), Substring(line).unicodeScalars.contains(where: isHidden) {
                        add(path, "added line with invisible or direction-changing characters")
                    }
                } else if starts("@@") {
                    inHunk = true
                } else if starts("new file mode 120000") || starts("new mode 120000") {
                    add(path, "new symlink")
                } else if starts("new file mode 100755") || starts("new mode 100755") {   // git's only executable mode
                    add(path, "becomes executable")
                } else if starts("GIT binary patch") {   // also any text file, when a .gitattributes says so
                    add(path, "binary change, its content is not shown")
                }
            }
        }
        return out
    }

    /// The patch as text for a terminal: control characters (escape sequences, carriage returns) and
    /// invisible or direction-changing characters are shown as `<U+XXXX>` so they cannot hide anything.
    public static func display(_ patch: Data) -> String {
        var text = ""
        for c in String(decoding: patch, as: UTF8.self).unicodeScalars {
            if c == "\n" || c == "\t" || !isHidden(c) && !isControl(c) { text.unicodeScalars.append(c) } else { text += String(format: "<U+%04X>", c.value) }
        }
        return text
    }

    private static func isControl(_ c: Unicode.Scalar) -> Bool {
        c.value < 0x20 || c.value == 0x7F || (0x80...0x9F).contains(c.value)
    }

    /// Zero-width, direction control (Trojan Source), soft hyphen, BOM and tag characters.
    private static func isHidden(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x00AD, 0x061C, 0x180E, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF, 0xE0000...0xE007F: true
        default: false
        }
    }

    /// The `b` path of a `diff --git` header, also when git quotes it (tab, newline, quote or backslash in the name).
    static func newPath(of line: Substring) -> String? {
        let rest = Array(line.utf8.dropFirst("diff --git ".utf8.count))
        func text(_ bytes: ArraySlice<UInt8>) -> String { String(decoding: bytes, as: UTF8.self) }
        /// Where `separator` first starts.
        func find(_ separator: String) -> Int? {
            let wanted = Array(separator.utf8)
            guard rest.count >= wanted.count else { return nil }
            return (0...(rest.count - wanted.count)).first { rest[$0...].starts(with: wanted) }
        }
        if rest.starts(with: "a/".utf8) {
            // Without a rename both sides are the same name, which may itself contain " b/".
            let half = rest.count / 2
            if rest.count % 2 == 1, rest[half...].starts(with: " b/".utf8), rest[2..<half] == rest[(half + 3)...] { return text(rest[(half + 3)...]) }
            if let at = find(" b/") { return text(rest[(at + 3)...]) }
            if let at = find(" \"b/") { return unquote(Substring(text(rest[(at + 1)...]))) }
        } else if rest.starts(with: "\"a/".utf8) {
            if let at = find(" \"b/") { return unquote(Substring(text(rest[(at + 1)...]))) }
            if let at = find("\" b/") { return text(rest[(at + 4)...]) }
        }
        return nil
    }

    private static func unquote(_ quoted: Substring) -> String? {
        let quoted = quoted.unicodeScalars
        guard quoted.starts(with: "\"b/".unicodeScalars), quoted.count > 4, quoted.last == "\"" else { return nil }
        var out = String.UnicodeScalarView()
        var escaped = false
        for c in quoted.dropFirst(3).dropLast() {
            if escaped {
                out.append(c == "t" ? "\t" : c == "n" ? "\n" : c)
                escaped = false
            } else if c == "\\" { escaped = true } else { out.append(c) }
        }
        return String(out)
    }
}
