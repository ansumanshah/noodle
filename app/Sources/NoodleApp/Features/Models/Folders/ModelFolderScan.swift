import Foundation
import PDFKit

/// The files of a folder that can be searched, and what was left out and why, so the chip can say so.
struct ModelFolderScan: Equatable, Sendable {
    struct Stamp: Equatable, Sendable {
        let path: String
        let size: Int
        let modified: Double
    }

    static let maximumFiles = 2_000
    static let maximumTotalBytes = 200_000_000
    /// Dependency folders that would fill the file limit with code nobody asked about.
    static let ignoredFolders: Set<String> = ["node_modules", "Pods", "DerivedData"]

    var files: [Stamp] = []
    /// Hidden files and folders, and dependency folders, each counted once.
    var hidden = 0
    /// Images, archives, binaries and other files without text.
    var unsupported = 0
    /// Single files over the per-file input cap.
    var tooLarge = 0
    /// Readable files past the file count or total size limit.
    var overLimit = 0

    /// Walks `root` without following links or entering packages. Files are taken in path order until a limit is hit.
    static func scan(_ root: URL) -> ModelFolderScan {
        var scan = ModelFolderScan()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants]) else {
            return scan
        }
        let base = root.standardizedFileURL.path
        var candidates: [Stamp] = []
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isHidden == true || (values.isDirectory == true && ignoredFolders.contains(url.lastPathComponent)) {
                scan.hidden += 1
                if values.isDirectory == true { walker.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true else { continue }
            guard ModelDocumentText.isDocument(url) else { scan.unsupported += 1; continue }
            let size = values.fileSize ?? 0
            guard size <= ModelDocumentText.maximumInputBytes else { scan.tooLarge += 1; continue }
            let path = String(url.standardizedFileURL.path.dropFirst(base.count).drop { $0 == "/" })
            candidates.append(Stamp(path: path, size: size, modified: values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0))
        }
        var total = 0
        for stamp in candidates.sorted(by: { $0.path < $1.path }) {
            if scan.files.count < maximumFiles, total + stamp.size <= maximumTotalBytes {
                scan.files.append(stamp)
                total += stamp.size
            } else {
                scan.overLimit += 1
            }
        }
        return scan
    }

    /// One file's passages. PDFs are split per page so a citation names the page; other files use the chat's
    /// document reader, which refuses binary content and keeps the first `ModelDocumentText.maximumBytes`.
    static func passages(of url: URL, file: String) throws -> (chunks: [ModelFolderChunk], shortened: Bool) {
        if url.pathExtension.lowercased() == "pdf" {
            guard let pdf = PDFDocument(url: url) else { throw ModelDocumentText.Failure(String(localized: "\(file) couldn’t be read.")) }
            let chunks = (0 ..< pdf.pageCount).flatMap { number in
                ModelFolderChunker.chunks(pdf.page(at: number)?.string ?? "", file: file, page: number + 1)
            }
            return (chunks, false)
        }
        let document = try ModelDocumentText.extract(url: url)
        return (ModelFolderChunker.chunks(document.text, file: file), document.truncated)
    }
}
