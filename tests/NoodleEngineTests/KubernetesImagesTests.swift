import Foundation
import Testing
@testable import NoodleCLI

@Suite struct KubernetesImagesTests {
    private func pods(_ json: String) throws -> [[String: Any]] {
        try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
    }

    @Test func podsThatCannotPullNameTheirImages() throws {
        let waiting = try pods("""
        [{"status":{"containerStatuses":[
            {"name":"a","image":"app:dev","state":{"waiting":{"reason":"ImagePullBackOff"}}},
            {"name":"b","image":"ok:1","state":{"waiting":{"reason":"ContainerCreating"}}},
            {"name":"c","image":"up:1","state":{"running":{}}}]}},
         {"status":{"initContainerStatuses":[{"name":"i","image":"init:dev","state":{"waiting":{"reason":"ErrImageNeverPull"}}}]}}]
        """)
        #expect(KubernetesImages.missingImages(waiting) == ["app:dev", "init:dev"])
    }

    @Test func aReplacedBuildIsRemovedOnlyWhenNoTagHasIt() {
        var record = KubernetesImageRecord()
        record.finish(["app:dev", "app:1"], id: "one", problem: nil)
        record.finish(["app:dev"], id: "two", problem: nil)
        #expect(record.replaced.isEmpty)
        record.finish(["app:1"], id: "two", problem: nil)
        #expect(record.replaced == ["one"])
    }

    @Test func aFailedCopyKeepsWhatTheClusterHas() {
        var record = KubernetesImageRecord()
        record.finish(["app:dev"], id: "one", problem: nil)
        record.finish(["app:dev"], id: "two", problem: "no space")
        #expect(record.copied["app:dev"] == "one")
        #expect(record.problems["app:dev"]?.image == "two")
        record.finish(["app:dev"], id: "three", problem: nil)
        #expect(record.problems.isEmpty)
        #expect(record.replaced == ["one"])
    }

    @Test func aPodThatAlwaysAsksTheRegistryGetsNoCopy() throws {
        let waiting = try pods("""
        [{"spec":{"containers":[{"name":"a","imagePullPolicy":"Always"}]},
          "status":{"containerStatuses":[{"name":"a","image":"app:latest","state":{"waiting":{"reason":"ErrImagePull"}}}]}}]
        """)
        #expect(KubernetesImages.missingImages(waiting).isEmpty)
    }
}
