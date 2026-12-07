import Foundation

/// How many requests a model server runs at once, kept in `<root>/models/parallel.json` so the CLI and app agree.
/// Unset means each engine's own default (llama.cpp 4 slots, mlx-serve 1). It reaches the runtime as a launch
/// argument, so a running server keeps its value until the next start.
public enum ModelParallelSetting {
    private struct Saved: Codable { let parallel: Int }

    public static let range = 1...16

    public static func file(root: URL) -> URL { root.appendingPathComponent("models/parallel.json") }

    /// The saved count, or nil when none is saved, the file is unreadable or the value is out of range.
    public static func saved(root: URL) -> Int? {
        guard let data = try? Data(contentsOf: file(root: root)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data), range.contains(saved.parallel) else { return nil }
        return saved.parallel
    }

    /// Parses user text into a valid count.
    public static func parse(_ text: String) throws -> Int {
        guard let value = Int(text), range.contains(value) else {
            throw MLXServeError("parallel requests must be a whole number from \(range.lowerBound) to \(range.upperBound)")
        }
        return value
    }

    /// Saves `value`, or restores the engine default when nil.
    public static func set(_ value: Int?, root: URL) throws {
        let target = file(root: root)
        guard let value else {
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            return
        }
        guard range.contains(value) else {
            throw MLXServeError("parallel requests must be a whole number from \(range.lowerBound) to \(range.upperBound)")
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(Saved(parallel: value)).write(to: target, options: .atomic)
    }
}
