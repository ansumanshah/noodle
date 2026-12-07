import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// What the running model reads, from `GET /v1/models`.
struct ModelInputSupport: Equatable, Sendable {
    var images = false
    var video = false
    var audio = false
    /// The running model's context window in tokens, when the server reports `context_length`.
    var contextLength: Int?
}
