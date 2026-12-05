import Foundation
import NoodleCore

extension ModelsPageStore {
    func importWeights(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        let slug = stem.replacingOccurrences(of: "[^a-z0-9.-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        let id = slug.isEmpty ? "local-model" : String(slug.prefix(63))
        await perform(.importWeights(url, id: id))
    }

    /// Refuses a download up front when the disk cannot hold it, instead of failing near the end.
    func noRoomProblem(for id: String) -> Problem? {
        guard let bytes = models.first(where: { $0.id == id })?.bytes, let free = DiskSpace.free(at: NSHomeDirectory()),
              !DiskSpace.hasRoom(for: bytes, free: free) else { return nil }
        let size = { (n: Double) in Int64(n).formatted(.byteCount(style: .file)) }
        return Problem(title: String(localized: "Not enough disk space"),
                       detail: String(localized: "This model needs about \(size(Double(bytes) * 1.2)) and \(size(Double(free))) is free. Free some space, or pick a smaller model."))
    }

    /// Offline, disk full and timeouts in the same plain words as Docker setup; anything else as the CLI said it.
    static func plain(_ error: Error) -> String {
        let cause = SetupProblem.classify(code: 1, output: error.localizedDescription)
        switch cause {
        case .noNetwork, .diskFull, .timedOut: return "\(cause.title). \(cause.advice)"
        default: return error.localizedDescription
        }
    }
}
