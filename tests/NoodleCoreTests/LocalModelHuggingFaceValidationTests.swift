import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleModels

/// Metadata and receipt validation for `LocalModelHuggingFaceTests`.
extension LocalModelHuggingFaceTests {
    @Test(arguments: ["../model.gguf", "/model.gguf", "folder/../model.gguf", "folder//model.gguf",
                      "./model.gguf", "folder\\model.gguf", "%2e%2e/model.gguf", "bad\nmodel.gguf"])
    func rejectsUnsafeRemoteFilenames(_ filename: String) {
        #expect(throws: LocalModelHuggingFace.Failure.self) { try resolve([file(filename)]) }
    }

    @Test func escapesNestedDownloadPathsAndPinsReturnedCommit() throws {
        let receipt = try resolve([file("sub folder/model #1?Q4_K_M.gguf")])
        #expect(try receipt.downloadURL().absoluteString == "https://huggingface.co/Org/Repo/resolve/\(revision)/sub%20folder/model%20%231%3FQ4_K_M.gguf")
        let url = try receipt.downloadURL()
        #expect(url.query == nil && url.fragment == nil)
    }

    @Test(arguments: ["", "main", "../main", String(repeating: "a", count: 39), String(repeating: "z", count: 40)])
    func refusesMissingOrMutableRevision(_ revision: String) throws {
        let data = try metadata([file("model.gguf")], revision: revision)
        #expect(throws: LocalModelHuggingFace.Failure.self) {
            try LocalModelHuggingFace.resolve(data, for: .init("hf.co/Org/Repo"))
        }
    }

    @Test(arguments: ["", String(repeating: "a", count: 63), String(repeating: "g", count: 64), "sha256:" + String(repeating: "a", count: 64), "../../escape"])
    func refusesInvalidLFSHashes(_ hash: String) {
        #expect(throws: LocalModelHuggingFace.Failure.self) { try resolve([file("model.gguf", hash: hash)]) }
    }

    @Test func requiresLFSHashRatherThanGitBlobID() throws {
        let missing: [String: Any] = ["rfilename": "model.gguf", "size": 100, "blobId": hash]
        #expect(throws: LocalModelHuggingFace.Failure.self) { try resolve([missing]) }
        let noHash: [String: Any] = ["rfilename": "model.gguf", "size": 100, "lfs": ["size": 100]]
        #expect(throws: LocalModelHuggingFace.Failure.self) { try resolve([noHash]) }
    }

    @Test func acceptsSiblingOrLFSSizeButRejectsConflicts() throws {
        let siblingSize: [String: Any] = ["rfilename": "model.gguf", "size": 101, "lfs": ["sha256": hash]]
        let lfsSize: [String: Any] = ["rfilename": "model.gguf", "lfs": ["sha256": hash, "size": 102]]
        #expect(try resolve([siblingSize]).bytes == 101)
        #expect(try resolve([lfsSize]).bytes == 102)
        let conflict: [String: Any] = ["rfilename": "model.gguf", "size": 101, "lfs": ["sha256": hash, "size": 102]]
        #expect(throws: LocalModelHuggingFace.Failure.self) { try resolve([conflict]) }
        #expect(throws: LocalModelHuggingFace.Failure.self) { try resolve([file("model.gguf", bytes: 0)]) }
        let missing: [String: Any] = ["rfilename": "model.gguf", "lfs": ["sha256": hash]]
        #expect(throws: LocalModelHuggingFace.Failure.self) { try resolve([missing]) }
    }

    @Test(arguments: [(UInt64(1) << 40) + 1, UInt64(Int64.max), UInt64.max - (1 << 30), UInt64.max])
    func rejectsUnrealisticMetadataAndReceiptSizes(_ bytes: UInt64) throws {
        // Literal integers preserve the hostile value exactly, including UInt64.max.
        let metadataJSON = """
        {"sha":"\(revision)","siblings":[{"rfilename":"model.gguf","size":\(bytes),"lfs":{"sha256":"\(hash)","size":\(bytes)}}]}
        """
        #expect(throws: LocalModelHuggingFace.Failure.self) {
            try LocalModelHuggingFace.resolve(Data(metadataJSON.utf8), for: .init("hf.co/Org/Repo"))
        }
        let receiptJSON = """
        {"logicalID":"hf.co/Org/Repo","revision":"\(revision)","filename":"model.gguf","sha256":"sha256:\(hash)","bytes":\(bytes)}
        """
        #expect(throws: LocalModelHuggingFace.Failure.self) {
            try JSONDecoder().decode(LocalModelHuggingFace.Receipt.self, from: Data(receiptJSON.utf8))
        }
    }

    @Test func acceptsFileSizeAtSanityLimit() throws {
        let bytes = UInt64(1) << 40
        #expect(try resolve([file("model.gguf", bytes: bytes)]).bytes == bytes)
    }

    @Test func receiptRoundTripRetainsProvenanceAndValidatesUntrustedJSON() throws {
        let receipt = try resolve([file("nested/model.Q4_K_M.gguf", hash: hash.uppercased())], id: "hf.co/Org/Repo:Q4_K_M")
        let data = try JSONEncoder().encode(receipt)
        #expect(try JSONDecoder().decode(LocalModelHuggingFace.Receipt.self, from: data) == receipt)
        #expect(receipt.sha256 == "sha256:" + hash)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["filename"] = "../outside.gguf"
        let unsafe = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: LocalModelHuggingFace.Failure.self) {
            try JSONDecoder().decode(LocalModelHuggingFace.Receipt.self, from: unsafe)
        }
    }

    @Test func receiptRejectsFilenameForAnotherQuantization() {
        #expect(throws: LocalModelHuggingFace.Failure.self) {
            try LocalModelHuggingFace.Receipt(logicalID: "hf.co/Org/Repo:Q8_0", revision: revision,
                                            filename: "model.Q4_K_M.gguf", sha256: "sha256:" + hash, bytes: 100)
        }
    }

    @Test func rejectsIncompleteMetadata() {
        for json in [#"{"siblings":[]}"#, #"{"sha":"main"}"#, #"{"sha":null,"siblings":[]}"#] {
            #expect(throws: (any Error).self) {
                try LocalModelHuggingFace.resolve(Data(json.utf8), for: .init("hf.co/Org/Repo"))
            }
        }
    }
}
