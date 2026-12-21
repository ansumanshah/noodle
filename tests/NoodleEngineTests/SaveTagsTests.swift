import Foundation
import Testing
@testable import NoodleImages

/// `docker save` writes only the tags the command named, as Docker does.
@Suite struct SaveTagsTests {
    private let img = LocalImage(id: "sha256:" + String(repeating: "ab", count: 32), manifestDigest: nil,
                                 repoTags: ["alpine:3.22", "alpine:latest", "e2e/oci:1"], repoDigests: [], config: ImageConfig(),
                                 layers: [], created: Date(), os: "linux", architecture: "arm64", variant: nil, parent: "", comment: "")

    @Test func aTagSavesOnlyThatTag() {
        #expect(SaveOCILayout.named([("e2e/oci:1", img)]).map(\.repoTags) == [["e2e/oci:1"]])
    }

    @Test func aRepositoryWithoutATagSavesEveryTagOfIt() {
        #expect(SaveOCILayout.named([("alpine", img)]).map(\.repoTags) == [["alpine:3.22", "alpine:latest"]])
    }

    @Test func anIDSavesNoTags() {
        #expect(SaveOCILayout.named([("abab", img)]).map(\.repoTags) == [[]])
    }

    @Test func oneImageNamedTwiceIsWrittenOnceWithBothTags() {
        #expect(SaveOCILayout.named([("alpine:3.22", img), ("e2e/oci:1", img)]).map(\.repoTags) == [["alpine:3.22", "e2e/oci:1"]])
    }
}
