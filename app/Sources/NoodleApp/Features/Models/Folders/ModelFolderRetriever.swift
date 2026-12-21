import Foundation

/// Cosine top-k over an index whose vectors are already unit length.
enum ModelFolderRetriever {
    struct Hit: Equatable, Sendable {
        let chunk: ModelFolderChunk
        let score: Float
    }

    static func normalized(_ vector: [Float]) -> [Float] {
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? vector.map { $0 / length } : vector
    }

    /// The `count` passages closest to `query`, best first. A query of the wrong length finds nothing.
    static func top(_ count: Int, query: [Float], in index: ModelFolderIndex) -> [Hit] {
        let dimensions = index.dimensions
        guard count > 0, dimensions > 0, query.count == dimensions else { return [] }
        let query = normalized(query)
        let scores: [Float] = index.vectors.withUnsafeBufferPointer { vectors in
            (0 ..< index.chunks.count).map { row in
                var sum: Float = 0
                for column in 0 ..< dimensions { sum += vectors[row * dimensions + column] * query[column] }
                return sum
            }
        }
        return scores.indices.sorted { scores[$0] > scores[$1] }.prefix(count).map { Hit(chunk: index.chunks[$0], score: scores[$0]) }
    }
}
