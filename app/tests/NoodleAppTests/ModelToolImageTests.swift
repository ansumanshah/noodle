import AppKit
import Foundation
import Testing
@testable import NoodleApp

/// Images a chat tool returns: queued for vision models, described for the rest, kept for the transcript.
@MainActor @Suite struct ModelToolImageTests {
    private static func png() throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private func folder() throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tool-image-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Self.png().write(to: url.appendingPathComponent("pic.png"))
        return url.resolvingSymlinksInPath().path
    }

    private func read(_ session: ModelToolSession, in root: String) async -> String {
        let request = ModelToolRequest(id: "c1", name: "read_file", arguments: #"{"path":"\#(root)/pic.png"}"#)
        return await session.run(request, context: .init(folders: [root]))
    }

    @Test func visionModelsGetTheImageAndTheTranscriptKeepsIt() async throws {
        let root = try folder()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("tool-image-home-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(atPath: root); try? FileManager.default.removeItem(at: home) }
        let session = ModelToolSession()
        session.acceptsImages = true
        session.home = home
        let text = await read(session, in: root)
        #expect(text.contains("image follows"))
        let images = session.takeImages()
        #expect(images.count == 1 && images[0].hasPrefix("data:image/jpeg;base64,") && session.takeImages().isEmpty)
        let call = try #require(session.live.first)
        #expect(call.state == .done)
        let name = try #require(call.image)
        #expect(ModelChatAttachments.load(name, home: home) != nil)
        #expect(ModelToolCardText.thumbnail(call, home: home) != nil)
    }

    @Test func modelsWithoutVisionAreToldInWords() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let session = ModelToolSession()
        let text = await read(session, in: root)
        #expect(text.contains("cannot see images") && session.takeImages().isEmpty)
    }

    /// A cancelled turn never takes its images; they must not ride along with the next question.
    @Test func aNewTurnDropsImagesTheCancelledOneQueued() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let session = ModelToolSession()
        session.acceptsImages = true
        _ = await read(session, in: root)
        session.begin()
        #expect(session.takeImages().isEmpty)
    }

    @Test func aWebImageComesBackAsAnImage() async throws {
        let session = ModelToolSession()
        session.acceptsImages = true
        let data = try Self.png()
        session.readPage = { _ in ("", data.count, data) }
        let reply = await session.run(.init(id: "w", name: "read_web_page", arguments: #"{"url":"https://example.com/a.png"}"#), context: .init())
        #expect(reply.contains("image follows") && session.takeImages().count == 1)
    }
}
