import Foundation

/// A passage of one file, with where it starts so a citation can point at it.
struct ModelFolderChunk: Codable, Equatable, Sendable {
    /// Path relative to the folder.
    let file: String
    /// 1-based PDF page; nil for text files.
    let page: Int?
    /// 1-based line in the file (or in the page) where the passage starts.
    let line: Int
    let text: String
}

/// Splits extracted text into passages small enough to embed and to quote in a prompt.
enum ModelFolderChunker {
    static let targetCharacters = 1_500
    static let overlapCharacters = 200

    /// Breaks at line ends into passages of about `target` characters; the last lines of one passage start the next,
    /// so a sentence on the boundary is found from either side. A line longer than `target` is cut into pieces.
    static func chunks(_ text: String, file: String, page: Int? = nil,
                       target: Int = targetCharacters, overlap: Int = overlapCharacters) -> [ModelFolderChunk] {
        let lines = pieces(text, target: target)
        var result: [ModelFolderChunk] = []
        var start = 0
        while start < lines.count {
            var end = start, size = 0
            while end < lines.count, size == 0 || size + lines[end].text.count <= target {
                size += lines[end].text.count + 1
                end += 1
            }
            let body = lines[start..<end].map(\.text).joined(separator: "\n")
            if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(ModelFolderChunk(file: file, page: page, line: lines[start].line, text: body))
            }
            guard end < lines.count else { break }
            // Step back over whole lines for the overlap, always leaving at least one line of progress.
            var back = end, kept = 0
            while back - 1 > start, kept + lines[back - 1].text.count <= overlap {
                back -= 1
                kept += lines[back].text.count + 1
            }
            start = back
        }
        return result
    }

    /// Lines with their 1-based number; `Character.isNewline` also splits `\r\n`.
    private static func pieces(_ text: String, target: Int) -> [(line: Int, text: Substring)] {
        var result: [(line: Int, text: Substring)] = []
        for (number, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            var rest = line[...]
            repeat {
                let cut = rest.index(rest.startIndex, offsetBy: target, limitedBy: rest.endIndex) ?? rest.endIndex
                result.append((number + 1, rest[..<cut]))
                rest = rest[cut...]
            } while !rest.isEmpty
        }
        return result
    }
}
