import Foundation
import NoodleCore

/// The Hub contract used by local GGUF pulls. Parsing and selection do not perform network I/O.
public enum LocalModelHuggingFace {
    // A local single-file model cannot plausibly need more than 1 TiB. Bound untrusted
    // sizes before they reach download counters, filesystem offsets or memory estimates.
    private static let maximumFileBytes: UInt64 = 1 << 40

    public struct Failure: LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    /// One file of a split GGUF model.
    public struct Shard: Codable, Equatable, Sendable {
        public let filename: String
        public let sha256: String
        public let bytes: UInt64

        public init(filename: String, sha256: String, bytes: UInt64) {
            self.filename = filename
            self.sha256 = sha256
            self.bytes = bytes
        }
    }

    /// Stored beside the weights in the same atomic directory installation. A single-file model keeps its
    /// original on-disk shape; a split model adds `shards` (every file, in order) while the top-level
    /// filename, sha256 and bytes keep describing the first shard.
    public struct Receipt: Codable, Equatable, Sendable {
        public let logicalID: String
        public let revision: String
        public let filename: String
        /// Digest spelling shared with the existing download verifier.
        public let sha256: String
        public let bytes: UInt64
        public let shards: [Shard]?
        /// The part that hears and speaks (`mmproj`), which llama.cpp loads beside the weights. Only pinned entries have one.
        public let projector: Shard?

        private enum CodingKeys: String, CodingKey { case logicalID, revision, filename, sha256, bytes, shards, projector }

        /// Every file to download and verify: the weights in shard order, then the projector.
        public var files: [Shard] { weights + (projector.map { [$0] } ?? []) }
        private var weights: [Shard] { shards ?? [Shard(filename: filename, sha256: sha256, bytes: bytes)] }
        public var totalBytes: UInt64 { files.reduce(0) { $0 + $1.bytes } }
        /// Names inside the install directory. Shards keep their original basenames because llama.cpp finds
        /// the siblings of a split model from the first shard's name; a single file is `model.gguf`.
        public var storedNames: [String] {
            (shards.map { $0.map { Self.basename($0.filename) } } ?? ["model.gguf"]) + (projector == nil ? [] : [LlamaServer.projectorName])
        }

        static func basename(_ filename: String) -> String { String(filename.split(separator: "/").last ?? "") }

        public init(logicalID: String, revision: String, filename: String, sha256: String, bytes: UInt64,
                    shards: [Shard]? = nil, projector: Shard? = nil) throws {
            let reference = try Reference(logicalID)
            guard reference.id == logicalID, matches(revision, #"^[a-fA-F0-9]{40}$"#) else {
                throw Failure("Hugging Face metadata must include an immutable commit SHA")
            }
            let all = shards ?? [Shard(filename: filename, sha256: sha256, bytes: bytes)]
            guard all[0].filename == filename, all[0].sha256 == sha256, all[0].bytes == bytes else {
                throw Failure("receipt shard list does not start with its first file")
            }
            var normalized: [Shard] = []
            for file in all {
                guard validFilename(file.filename), file.filename.lowercased().hasSuffix(".gguf"),
                      !file.filename.lowercased().contains("mmproj"), !isDraftSidecar(file.filename),
                      isShard(file.filename) == (shards != nil) else {
                    throw Failure("unsafe or unsupported GGUF filename in Hugging Face metadata")
                }
                if let quantization = reference.quantization, !hasQuantization(quantization, filename: file.filename),
                   !hasQuantization("UD-" + quantization, filename: file.filename) {
                    throw Failure("GGUF filename does not match the receipt's quantization")
                }
                let hash = file.sha256.lowercased()
                guard hash.hasPrefix("sha256:"), Digest.isValid(hash), file.bytes >= 24 else {
                    throw Failure("GGUF metadata must include a valid LFS SHA-256 and file size")
                }
                guard file.bytes <= maximumFileBytes else {
                    throw Failure("GGUF file size exceeds the supported 1 TiB per-file limit")
                }
                normalized.append(Shard(filename: file.filename, sha256: hash, bytes: file.bytes))
            }
            if shards != nil {
                let infos = normalized.compactMap { shardInfo($0.filename) }
                guard infos.count == normalized.count, let first = infos.first, first.total == infos.count,
                      infos.allSatisfy({ $0.stem == first.stem && $0.total == first.total }),
                      infos.map(\.index) == Array(1...infos.count) else {
                    throw Failure("split GGUF shards are incomplete or out of order")
                }
            }
            if let projector {
                let hash = projector.sha256.lowercased()
                guard validFilename(projector.filename), Self.basename(projector.filename).lowercased().hasPrefix("mmproj"),
                      projector.filename.lowercased().hasSuffix(".gguf"), hash.hasPrefix("sha256:"), Digest.isValid(hash),
                      (24...maximumFileBytes).contains(projector.bytes) else {
                    throw Failure("unsafe or unsupported projector file in Hugging Face metadata")
                }
                self.projector = Shard(filename: projector.filename, sha256: hash, bytes: projector.bytes)
            } else { self.projector = nil }
            self.logicalID = logicalID
            self.revision = revision.lowercased()
            self.filename = filename
            self.sha256 = normalized[0].sha256
            self.bytes = bytes
            self.shards = shards == nil ? nil : normalized
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(logicalID: values.decode(String.self, forKey: .logicalID),
                          revision: values.decode(String.self, forKey: .revision),
                          filename: values.decode(String.self, forKey: .filename),
                          sha256: values.decode(String.self, forKey: .sha256),
                          bytes: values.decode(UInt64.self, forKey: .bytes),
                          shards: values.decodeIfPresent([Shard].self, forKey: .shards),
                          projector: values.decodeIfPresent(Shard.self, forKey: .projector))
        }

        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(logicalID, forKey: .logicalID)
            try values.encode(revision, forKey: .revision)
            try values.encode(filename, forKey: .filename)
            try values.encode(sha256, forKey: .sha256)
            try values.encode(bytes, forKey: .bytes)
            try values.encodeIfPresent(shards, forKey: .shards)
            try values.encodeIfPresent(projector, forKey: .projector)
        }

        public func downloadURL(_ filename: String? = nil) throws -> URL {
            let filename = filename ?? self.filename
            // Each component is escaped separately; separators cannot turn into query strings or fragments.
            let reference = try Reference(logicalID)
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            let escaped = try filename.split(separator: "/").map { part -> String in
                guard let encoded = String(part).addingPercentEncoding(withAllowedCharacters: allowed) else { throw Failure("unsafe GGUF filename \(filename)") }
                return encoded
            }.joined(separator: "/")
            guard let url = URL(string: "https://huggingface.co/\(reference.organization)/\(reference.repository)/resolve/\(revision)/\(escaped)") else {
                throw Failure("cannot build a download URL for \(filename)")
            }
            return url
        }
    }

    private struct Metadata: Decodable {
        let sha: String
        let siblings: [Sibling]
    }

    private struct Sibling: Decodable {
        struct LFS: Decodable {
            let sha256: String?
            let size: UInt64?
        }
        let rfilename: String
        let size: UInt64?
        let lfs: LFS?
        var bytes: UInt64? { lfs?.size ?? size }
    }

    public static func resolve(_ data: Data, for reference: Reference) throws -> Receipt {
        let metadata = try JSONDecoder().decode(Metadata.self, from: data)
        guard matches(metadata.sha, #"^[a-fA-F0-9]{40}$"#) else {
            throw Failure("Hugging Face metadata is missing an immutable commit SHA")
        }
        let ggufs = metadata.siblings.filter {
            $0.rfilename.lowercased().hasSuffix(".gguf") && !$0.rfilename.lowercased().contains("mmproj")
                && !isDraftSidecar($0.rfilename)
        }
        guard !ggufs.isEmpty else {
            throw Failure("this repository has no runnable GGUF weights (mmproj files and draft/MTP sidecars are skipped)")
        }
        guard ggufs.allSatisfy({ validFilename($0.rfilename) }) else {
            throw Failure("unsafe GGUF filename in Hugging Face metadata")
        }
        let preferred = reference.quantization ?? "Q4_K_M"
        // Unsloth's UD- files only stand in for a bare token when no plain file carries it.
        var matching = ggufs.filter { hasQuantization(preferred, filename: $0.rfilename) }
        if matching.isEmpty { matching = ggufs.filter { hasQuantization("UD-" + preferred, filename: $0.rfilename) } }
        if reference.quantization != nil, matching.isEmpty {
            throw Failure("no GGUF file matches quantization \(preferred) exactly")
        }
        let candidates = matching.isEmpty ? ggufs : matching
        // A split model is one unit: every shard of one set, or nothing.
        var units = candidates.filter { !isShard($0.rfilename) }.map { [$0] }
        var sets: [String: [Sibling]] = [:]
        for file in candidates {
            if let info = shardInfo(file.rfilename) { sets["\(info.stem)/\(info.total)", default: []].append(file) }
        }
        var incomplete = false
        for set in sets.values {
            let sorted = set.compactMap { file in shardInfo(file.rfilename).map { (file: file, info: $0) } }.sorted { $0.info.index < $1.info.index }
            if let total = sorted.first?.info.total, sorted.map(\.info.index) == Array(1...total) {
                units.append(sorted.map(\.file))
            } else { incomplete = true }
        }
        guard !units.isEmpty else {
            throw Failure(incomplete ? "the split GGUF shard set is incomplete in this repository"
                                     : "this repository has no runnable GGUF weights")
        }
        // Fail closed instead of silently changing quantization when the chosen weights lack metadata.
        let validated = try units.map { unit -> Receipt in
            let files = try unit.map { file -> Shard in
                guard let hash = file.lfs?.sha256, matches(hash, #"^[a-fA-F0-9]{64}$"#),
                      let bytes = file.bytes else {
                    throw Failure("GGUF \(file.rfilename) is missing a valid LFS SHA-256 or file size")
                }
                if let size = file.size, let lfsSize = file.lfs?.size, size != lfsSize {
                    throw Failure("conflicting file sizes for GGUF \(file.rfilename)")
                }
                return Shard(filename: file.rfilename, sha256: "sha256:" + hash, bytes: bytes)
            }
            return try Receipt(logicalID: reference.id, revision: metadata.sha, filename: files[0].filename,
                               sha256: files[0].sha256, bytes: files[0].bytes,
                               shards: unit.count > 1 || isShard(files[0].filename) ? files : nil)
        }
        return validated.sorted {
            $0.totalBytes == $1.totalBytes ? $0.filename < $1.filename : $0.totalBytes < $1.totalBytes
        }[0]
    }

    private static func hasQuantization(_ quantization: String, filename: String) -> Bool {
        let basename = String(filename.split(separator: "/").last ?? "")
        // Keep underscores inside quantization tokens: Q4_K cannot select Q4_K_M,
        // and K_M cannot select the suffix of Q4_K_M. A model_name_ prefix is allowed.
        let pattern = #"(?i)(?<![a-z0-9])(?:UD-)?(?:IQ[0-9]+|Q[0-9]+|TQ[0-9]+|BF16|F16|F32|FP16|FP32|MXFP[0-9]+|NVFP[0-9]+)(?:_[a-z0-9]+)*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        return regex.matches(in: basename, range: NSRange(basename.startIndex..., in: basename)).contains { match in
            guard let range = Range(match.range, in: basename) else { return false }
            return basename[range].uppercased() == quantization
        }
    }

    /// All shards of the split model whose first shard is `first`, in order; empty for a single file.
    public static func siblingShards(of first: URL) -> [URL] {
        let folder = first.deletingLastPathComponent()
        guard let info = shardInfo(first.lastPathComponent), info.index == 1,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        let found = names.compactMap { name in shardInfo(name).flatMap { $0.stem == info.stem && $0.total == info.total ? (name, $0.index) : nil } }
        return found.sorted { $0.1 < $1.1 }.map { folder.appendingPathComponent($0.0) }
    }

    private static func isShard(_ filename: String) -> Bool { shardInfo(filename) != nil }

    /// `<stem>-00001-of-00002.gguf`, with the folder kept in the stem.
    private static func shardInfo(_ filename: String) -> (stem: String, index: Int, total: Int)? {
        guard let regex = try? NSRegularExpression(pattern: #"^(.+)-([0-9]{1,6})-of-([0-9]{1,6})\.gguf$"#, options: .caseInsensitive),
              let match = regex.firstMatch(in: filename, range: NSRange(filename.startIndex..., in: filename)),
              let stem = Range(match.range(at: 1), in: filename), let index = Range(match.range(at: 2), in: filename),
              let total = Range(match.range(at: 3), in: filename),
              let i = Int(filename[index]), let n = Int(filename[total]), i >= 1, n >= 2, n <= 1_000 else { return nil }
        return (String(filename[stem]).lowercased(), i, n)
    }

    private static func isDraftSidecar(_ filename: String) -> Bool {
        let basename = String(filename.split(separator: "/").last ?? "")
        // Match draft sidecar conventions in the basename, plus the repo folders that hold sidecars (MTP/, engram/).
        let folders = filename.lowercased().split(separator: "/").dropLast()
        return ["mtp-", "dflash-", "eagle3-", "dspark-"].contains { basename.contains($0) }
            || folders.contains { $0 == "mtp" || $0 == "engram" }
    }

    private static func validFilename(_ filename: String) -> Bool {
        guard filename.utf8.count <= 1_024, !filename.contains("\\"), !filename.contains("%"),
              !filename.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
        return filename.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255
        }
    }

    static func matches(_ value: String, _ pattern: String) -> Bool {
        guard let range = value.range(of: pattern, options: .regularExpression) else { return false }
        return !pattern.hasPrefix("^") || range == value.startIndex..<value.endIndex
    }
}
