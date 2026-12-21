import Foundation

extension LlamaServer {
    /// Metadata key names from the first 64 KiB of a GGUF header, up to the first key that runs past it.
    public static func keys(ofGGUF url: URL) -> Set<String> {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1 << 16) else { return [] }
        var reader = GGUFHeader(data: data)
        guard let header = reader.start() else { return [] }
        var keys: Set<String> = []
        for _ in 0..<min(header.keys, 256) {
            guard let key = reader.string(), let type = reader.read(UInt32.self) else { break }
            keys.insert(key)
            guard reader.skip(type: type) else { break }
        }
        return keys
    }
}
