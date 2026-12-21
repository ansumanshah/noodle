import Foundation

/// A unified diff of two texts, line by line, so every edit is shown before it is written.
public enum LineDiff {
    enum Op: Equatable {
        case same(String), removed(String), added(String)
        var isSame: Bool { if case .same = self { return true }; return false }
        var inOld: Bool { if case .added = self { return false }; return true }
        var inNew: Bool { if case .removed = self { return false }; return true }
    }

    /// Common start and end are kept as is; the middle is matched by longest common subsequence.
    /// shortcut: the middle is quadratic in its length, fine for workflow files; use Myers if this ever diffs big files.
    static func ops(_ a: [String], _ b: [String]) -> [Op] {
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        let x = Array(a[head..<(a.count - tail)]), y = Array(b[head..<(b.count - tail)])
        var table = Array(repeating: Array(repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in stride(from: x.count - 1, through: 0, by: -1) {
            for j in stride(from: y.count - 1, through: 0, by: -1) {
                table[i][j] = x[i] == y[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var middle: [Op] = [], i = 0, j = 0
        while i < x.count || j < y.count {
            if i < x.count, j < y.count, x[i] == y[j] {
                middle.append(.same(x[i])); i += 1; j += 1
            } else if i < x.count, j == y.count || table[i + 1][j] >= table[i][j + 1] {
                middle.append(.removed(x[i])); i += 1
            } else {
                middle.append(.added(y[j])); j += 1
            }
        }
        return a[..<head].map(Op.same) + middle + a[(a.count - tail)...].map(Op.same)
    }

    /// Empty when the texts are equal. `context` unchanged lines surround each change.
    public static func unified(file: String, before: String, after: String, context: Int = 2) -> String {
        let all = ops(before.components(separatedBy: "\n"), after.components(separatedBy: "\n"))
        let changed = all.indices.filter { !all[$0].isSame }
        guard !changed.isEmpty else { return "" }
        var hunks: [Range<Int>] = []
        for index in changed {
            let range = max(0, index - context)..<min(all.count, index + context + 1)
            if let last = hunks.last, range.lowerBound <= last.upperBound {
                hunks[hunks.count - 1] = last.lowerBound..<range.upperBound
            } else { hunks.append(range) }
        }
        var lines = ["--- a/\(file)", "+++ b/\(file)"]
        for hunk in hunks {
            // Line numbers count the old and new lines before the hunk.
            let oldStart = all[..<hunk.lowerBound].filter(\.inOld).count
            let newStart = all[..<hunk.lowerBound].filter(\.inNew).count
            let body = all[hunk]
            let oldCount = body.filter(\.inOld).count, newCount = body.filter(\.inNew).count
            lines.append("@@ -\(oldStart + 1),\(oldCount) +\(newStart + 1),\(newCount) @@")
            for op in body {
                switch op {
                case .same(let s): lines.append(" " + s)
                case .removed(let s): lines.append("-" + s)
                case .added(let s): lines.append("+" + s)
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}
