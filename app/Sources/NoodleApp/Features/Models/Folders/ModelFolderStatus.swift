import Foundation

/// The words a search folder chip shows: one short line, and the full account of what was left out for its tooltip.
enum ModelFolderStatus {
    static func line(_ phase: ModelFolderStore.Phase?) -> String {
        switch phase {
        case nil: return String(localized: "Checking files")
        case .needsModel?: return String(localized: "Needs a search model")
        case .waiting?: return String(localized: "Indexes when a model is running")
        case .indexing(let progress)?:
            return progress.total == 0 ? String(localized: "Finding files")
                : String(localized: "Indexing \(progress.done) of \(progress.total) files")
        case .ready(let summary)?:
            let skipped = skippedCount(summary)
            let files = summary.files == 1 ? String(localized: "1 file") : String(localized: "\(summary.files) files")
            return skipped == 0 ? files : files + " · " + String(localized: "\(skipped) skipped")
        case .stopped(let summary)?: return String(localized: "Stopped after \(summary.files) files")
        case .failed?: return String(localized: "Couldn’t index")
        }
    }

    static func skippedCount(_ summary: ModelFolderIndexer.Summary) -> Int {
        summary.hidden + summary.unsupported + summary.tooLarge + summary.overLimit + summary.unreadable
    }

    /// Every limit that applied, in plain words; nothing is cut silently.
    static func details(_ phase: ModelFolderStore.Phase?) -> String {
        switch phase {
        case .ready(let summary)?, .stopped(let summary)?:
            var lines = [String(localized: "\(summary.files) files, \(summary.passages) passages searched.")]
            if summary.reused > 0 { lines.append(String(localized: "\(summary.reused) unchanged files were not read again.")) }
            if summary.overLimit > 0 {
                let files = ModelFolderScan.maximumFiles, megabytes = ModelFolderScan.maximumTotalBytes / 1_000_000
                let passages = ModelFolderIndexer.maximumPassages
                lines.append(String(localized: "\(summary.overLimit) files left out: a folder is searched up to \(files) files, \(megabytes) MB and \(passages) passages."))
            }
            if summary.shortened > 0 {
                lines.append(String(localized: "\(summary.shortened) long files: only their first \(ModelDocumentText.maximumBytes / 1_000) KB are searched."))
            }
            if summary.unsupported > 0 { lines.append(String(localized: "\(summary.unsupported) files skipped because they have no text, such as images and apps.")) }
            if summary.unreadable > 0 { lines.append(String(localized: "\(summary.unreadable) files couldn’t be read, such as scanned PDFs.")) }
            if summary.tooLarge > 0 { lines.append(String(localized: "\(summary.tooLarge) files over \(ModelDocumentText.maximumInputBytes / 1_000_000) MB skipped.")) }
            if summary.hidden > 0 { lines.append(String(localized: "\(summary.hidden) hidden or dependency folders and files skipped.")) }
            return lines.joined(separator: "\n")
        case .failed(let message)?: return message
        case .needsModel?: return String(localized: "Searching a folder needs a small embedding model that runs on this Mac.")
        case .waiting?: return String(localized: "Start a model and the folder is indexed in the background.")
        default: return String(localized: "Files stay on this Mac and are never copied.")
        }
    }
}
