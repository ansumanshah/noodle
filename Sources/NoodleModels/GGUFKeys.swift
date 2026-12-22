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

    // shortcut: reads 64 KiB, so it stops at the tokenizer arrays; llama.cpp writers put the architecture keys before them.
    /// F16 key and value bytes one token takes across every layer, from the header's layer, head and dimension keys.
    /// nil when a key is missing or the model has a sliding window, whose cache is far smaller than this and which
    /// this arithmetic does not model (Gemma 4 E2B). Also nil for an embedding model (it names a pooling type, or is a
    /// BERT): those keep no cache between requests, and Noodle starts llama.cpp for chat only.
    public static func kvBytesPerToken(ofGGUF url: URL) -> UInt64? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1 << 16) else { return nil }
        var reader = GGUFHeader(data: data)
        guard let header = reader.start() else { return nil }
        // Whole numbers by key; for an array, its sum and that it was an array.
        var numbers: [String: (value: UInt64, perLayer: Bool)] = [:], arch: String?
        for _ in 0..<min(header.keys, 512) {
            guard let key = reader.string(), let type = reader.read(UInt32.self) else { break }
            if type == 8, key == "general.architecture" {
                arch = reader.string()
            } else if let number = reader.integers(type: type) {
                numbers[key] = number
            } else if !reader.skip(type: type) {
                break
            }
        }
        guard let arch, !arch.contains("bert"), numbers["\(arch).pooling_type"] == nil,
              numbers["\(arch).attention.sliding_window"] == nil,
              let layers = numbers["\(arch).block_count"]?.value, let heads = numbers["\(arch).attention.head_count"].flatMap { $0.perLayer ? nil : $0.value },
              heads > 0, layers < 1024 else { return nil }
        // head_count_kv: one number for every layer, or one per layer. Absent means one per head.
        let kv = numbers["\(arch).attention.head_count_kv"]
        let keyLength = numbers["\(arch).attention.key_length"]?.value
        let valueLength = numbers["\(arch).attention.value_length"]?.value
        let headSize = numbers["\(arch).embedding_length"].map { $0.value / heads }
        guard let keys = keyLength ?? headSize, let values = valueLength ?? headSize else { return nil }
        // The header comes from a downloaded file: numbers no real model has are refused before any arithmetic.
        guard heads < 1 << 16, keys < 1 << 20, values < 1 << 20, (kv?.value ?? 0) < 1 << 24 else { return nil }
        let kvHeads = kv.map { $0.perLayer ? $0.value : $0.value * layers } ?? heads * layers
        return kvHeads * (keys + values) * 2
    }
}

extension GGUFHeader {
    /// A scalar whole number, or the sum of an array of them; nil (nothing consumed) for any other type.
    mutating func integers(type: UInt32) -> (value: UInt64, perLayer: Bool)? {
        if type == 9 {
            let start = offset
            guard let element = read(UInt32.self), let count = read(UInt64.self), count <= 1024,
                  let width = Self.sizes[element], [2, 3, 4, 5, 10, 11].contains(element) else { offset = start; return nil }
            var sum: UInt64 = 0
            for _ in 0..<count {
                guard let number = whole(width: width) else { offset = start; return nil }
                let (next, overflow) = sum.addingReportingOverflow(number)
                guard !overflow else { offset = start; return nil }
                sum = next
            }
            return (sum, true)
        }
        guard [2, 3, 4, 5, 10, 11].contains(type), let width = Self.sizes[type], let number = whole(width: width) else { return nil }
        return (number, false)
    }

    private mutating func whole(width: Int) -> UInt64? {
        switch width {
        case 2: read(UInt16.self).map { UInt64($0) }
        case 4: read(UInt32.self).map { UInt64($0) }
        default: read(UInt64.self)
        }
    }
}
