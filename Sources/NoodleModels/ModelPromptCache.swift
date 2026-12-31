import Foundation

/// Prompts the model servers keep on disk so a chat or an agent resumes without reading everything again.
/// The files hold what the model has read, so the folders are private to this user and can be emptied.
public enum ModelPromptCache {
    /// llama.cpp's folder. mlx-serve keeps its own under its private home.
    public static func llamaDirectory(in models: URL) -> URL {
        models.appendingPathComponent("llama-cache", isDirectory: true)
    }

    public static func directories(in models: URL) -> [URL] {
        [llamaDirectory(in: models), MLXServeLaunch.cacheDirectory(in: models)]
    }

    /// llama.cpp's limit in MiB: a tenth of the free space, 2 to 8 GB. Nil, so nothing is saved, below 10 GB free.
    public static func llamaLimitMB(freeBytes: UInt64) -> Int? {
        freeBytes < 10 << 30 ? nil : min(8, max(2, Int(min(freeBytes / 10, 1 << 50) >> 30))) * 1024
    }

    /// Makes the folder private and returns the flags. Empty when the disk is nearly full or the folder cannot be made:
    /// the model then runs without saving.
    public static func llamaArguments(in models: URL, freeBytes: UInt64? = nil) -> [String] {
        let folder = llamaDirectory(in: models), files = FileManager.default
        guard let limit = llamaLimitMB(freeBytes: freeBytes ?? MLXServeLaunch.freeDiskBytes(at: models)) else { return [] }
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        } catch { return [] }
        return ["--cache-disk", folder.path, "--cache-disk-max-size", String(limit)]
    }

    /// Empties both folders and keeps the folders themselves. Call only while no model server runs: a server writes
    /// the chats it still holds in memory when it stops.
    public static func clear(in models: URL) throws {
        for folder in directories(in: models) where FileManager.default.fileExists(atPath: folder.path) {
            for item in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                try FileManager.default.removeItem(at: item)
            }
        }
    }
}
