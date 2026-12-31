import Foundation
import NoodleModels
import Testing
@testable import NoodleCore

@Suite struct ModelPromptCacheTests {
    @Test(arguments: [(UInt64(9), Int?.none), (10, 2048), (45, 4096), (500, 8192)])
    func limitFollowsFreeSpaceAndStopsOnANearlyFullDisk(freeGB: UInt64, limit: Int?) {
        #expect(ModelPromptCache.llamaLimitMB(freeBytes: freeGB << 30) == limit)
    }

    @Test func folderIsPrivateEvenWhenItAlreadyExisted() throws {
        let models = scratchPath("prompt-cache")
        defer { try? FileManager.default.removeItem(at: models) }
        let folder = ModelPromptCache.llamaDirectory(in: models)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        #expect(ModelPromptCache.llamaArguments(in: models, freeBytes: 50 << 30)
                == ["--cache-disk", folder.path, "--cache-disk-max-size", "5120"])
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        #expect(ModelPromptCache.llamaArguments(in: models, freeBytes: 1 << 30).isEmpty)
    }

    @Test func clearEmptiesBothCachesAndNothingElse() throws {
        let models = scratchPath("prompt-cache-clear"), files = FileManager.default
        defer { try? files.removeItem(at: models) }
        try ModelPromptCache.clear(in: models)
        for folder in ModelPromptCache.directories(in: models) {
            try files.createDirectory(at: folder.appendingPathComponent("model"), withIntermediateDirectories: true)
            try Data("chat".utf8).write(to: folder.appendingPathComponent("a.cache"))
        }
        let history = models.appendingPathComponent("chat-history.json")
        try Data("[]".utf8).write(to: history)
        try ModelPromptCache.clear(in: models)
        for folder in ModelPromptCache.directories(in: models) {
            #expect(try files.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
        #expect(files.fileExists(atPath: history.path))
    }
}
