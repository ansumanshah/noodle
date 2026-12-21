import Foundation

/// The search index of one attached folder: passages and their unit-length vectors.
/// On disk it is one file, `<home>/models/folder-index/<folder id>.idx`: the magic `NFI1`, a little-endian UInt32
/// header length, a JSON header (everything but the vectors), then the vectors as raw little-endian Float32.
struct ModelFolderIndex: Equatable, Sendable {
    /// A file as it was when indexed; its passages follow those of the files before it.
    struct File: Codable, Equatable, Sendable {
        let path: String
        let size: Int
        let modified: Double
        let chunkCount: Int
    }

    var model: String
    var dimensions = 0
    var files: [File] = []
    var chunks: [ModelFolderChunk] = []
    /// `chunks.count * dimensions` floats.
    var vectors: [Float] = []
    /// False when indexing stopped early; the next attach picks up the rest.
    var complete = false

    struct Failure: Error {}

    private struct Header: Codable {
        let model: String
        let dimensions: Int
        let files: [File]
        let chunks: [ModelFolderChunk]
        let complete: Bool
    }

    private static let magic = Data("NFI1".utf8)

    static func directory(home: URL) -> URL {
        home.appendingPathComponent("models/folder-index", isDirectory: true)
    }

    static func file(_ id: UUID, home: URL) -> URL {
        directory(home: home).appendingPathComponent(id.uuidString + ".idx")
    }

    func encoded() throws -> Data {
        guard vectors.count == chunks.count * dimensions else { throw Failure() }
        let header = try JSONEncoder().encode(Header(model: model, dimensions: dimensions, files: files, chunks: chunks, complete: complete))
        var data = Self.magic
        withUnsafeBytes(of: UInt32(header.count).littleEndian) { data.append(contentsOf: $0) }
        data.append(header)
        // shortcut: writes host byte order, which is little-endian on every Mac this app runs on (Apple silicon only).
        vectors.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    init(model: String) { self.model = model }

    /// Where the JSON header sits in an index file.
    private static func headerRange(_ data: Data) throws -> Range<Int> {
        guard data.count >= 8, data.prefix(4) == magic else { throw Failure() }
        let length = data.dropFirst(4).prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << ($1.offset * 8) }
        guard data.count >= 8 + length else { throw Failure() }
        return 8 ..< 8 + length
    }

    init(data: Data) throws {
        let range = try Self.headerRange(data)
        let length = range.count
        let header = try JSONDecoder().decode(Header.self, from: data.subdata(in: range))
        // A damaged or crafted file must not overflow the size check below.
        guard (0 ... 8_192).contains(header.dimensions) else { throw Failure() }
        let floats = header.chunks.count * header.dimensions
        guard data.count - 8 - length == floats * MemoryLayout<Float>.size,
              header.files.reduce(0, { $0 + $1.chunkCount }) == header.chunks.count else { throw Failure() }
        var vectors = [Float](repeating: 0, count: floats)
        vectors.withUnsafeMutableBufferPointer { _ = data.copyBytes(to: $0, from: (8 + length) ..< data.count) }
        model = header.model
        dimensions = header.dimensions
        files = header.files
        chunks = header.chunks
        self.vectors = vectors
        complete = header.complete
    }

    func write(_ id: UUID, home: URL) throws {
        let folder = Self.directory(home: home)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try encoded().write(to: Self.file(id, home: home), options: [.atomic])
    }

    static func read(_ id: UUID, home: URL) -> ModelFolderIndex? {
        (try? Data(contentsOf: file(id, home: home), options: .mappedIfSafe)).flatMap { try? ModelFolderIndex(data: $0) }
    }

    /// The files an index lists, without loading its vectors: what a citation may open.
    static func indexedPaths(_ id: UUID, home: URL) -> Set<String> {
        struct Files: Decodable { let files: [File] }
        guard let data = try? Data(contentsOf: file(id, home: home), options: .mappedIfSafe),
              let range = try? headerRange(data),
              let header = try? JSONDecoder().decode(Files.self, from: data.subdata(in: range)) else { return [] }
        return Set(header.files.map(\.path))
    }

    /// Adds one file's passages and their vectors (each normalized to unit length).
    mutating func append(_ file: File, chunks: [ModelFolderChunk], vectors: [[Float]]) throws {
        guard chunks.count == vectors.count, file.chunkCount == chunks.count else { throw Failure() }
        if dimensions == 0 { dimensions = vectors.first?.count ?? 0 }
        guard vectors.allSatisfy({ $0.count == dimensions }) else { throw Failure() }
        files.append(file)
        self.chunks += chunks
        for vector in vectors { self.vectors += ModelFolderRetriever.normalized(vector) }
    }

    /// Each indexed file with its passages and vectors, for reuse when the file has not changed.
    func entries() -> [String: (file: File, chunks: ArraySlice<ModelFolderChunk>, vectors: ArraySlice<Float>)] {
        var result: [String: (file: File, chunks: ArraySlice<ModelFolderChunk>, vectors: ArraySlice<Float>)] = [:]
        var offset = 0
        for file in files {
            let range = offset ..< offset + file.chunkCount
            result[file.path] = (file, chunks[range], vectors[range.lowerBound * dimensions ..< range.upperBound * dimensions])
            offset += file.chunkCount
        }
        return result
    }
}
