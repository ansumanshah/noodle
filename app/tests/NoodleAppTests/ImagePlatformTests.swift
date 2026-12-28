import Foundation
import Testing
@testable import NoodleApp

/// One tag that holds an ARM and an Intel image.
@Suite struct ImagePlatformTests {
    static let both = ImageSummary(id: "sha256:arm", repoTags: ["alpine:3.22"], size: 17, created: 1_760_000_000, containers: 2, platforms: [
        ImagePlatform(id: "sha256:arm", architecture: "arm64", variant: "v8", size: 9, containers: 1),
        ImagePlatform(id: "sha256:intel", architecture: "amd64", size: 8, containers: 1),
    ])

    static func container(image: String, id: String) throws -> ContainerSummary {
        try JSONDecoder().decode(ContainerSummary.self, from: Data(#"{"Id":"c","Names":["/c"],"Image":"\#(image)","ImageID":"\#(id)"}"#.utf8))
    }

    @Test func readsEachVersionFromTheEngine() throws {
        let json = """
        {"Id":"sha256:arm","RepoTags":["alpine:3.22"],"Size":17,"Created":1,"Containers":2,"Manifests":[
          {"ID":"sha256:arm","ImageData":{"Platform":{"architecture":"arm64","os":"linux","variant":"v8"},"Size":{"Unpacked":9},"Containers":["b"]}},
          {"ID":"sha256:intel","ImageData":{"Platform":{"architecture":"amd64","os":"linux"},"Size":{"Unpacked":8},"Containers":["c"]}}]}
        """
        let image = try JSONDecoder().decode(ImageSummary.self, from: Data(json.utf8))
        #expect(image.platforms == Self.both.platforms)
        #expect(image.platforms.map(\.label) == ["ARM", "Intel"])
        #expect(image.platforms.map(\.name) == ["linux/arm64", "linux/amd64"])
    }

    @Test func anImageStillLoadsWhenVersionsAreMissingOrUnknown() throws {
        for manifests in ["", #","Manifests":null"#, #","Manifests":[{"ID":"x","Kind":"attestation"}]"#] {
            let image = try JSONDecoder().decode(ImageSummary.self, from: Data(#"{"Id":"sha256:a","Size":5\#(manifests)}"#.utf8))
            #expect(image.size == 5)
            #expect(image.platforms.isEmpty)
        }
    }

    @Test func aContainerOnTheIntelVersionCountsAsAUser() throws {
        #expect(Self.both.isUsed(by: try Self.container(image: "alpine:3.22", id: "sha256:intel")))
        #expect(Self.both.isUsed(by: try Self.container(image: "alpine:3.22", id: "sha256:arm")))
        #expect(!Self.both.isUsed(by: try Self.container(image: "alpine:3.22", id: "sha256:older")))
    }

    @Test func aContainerGetsTheSizeOfItsOwnVersion() {
        let plain = ImageSummary(id: "sha256:plain", repoTags: ["web:1"], size: 30, created: 0)
        #expect(ImageSummary.sizes([Self.both, plain]) == ["sha256:arm": 9, "sha256:intel": 8, "sha256:plain": 30])
    }

    @Test func aRepositoryCountsAVersionOnceEvenUnderTwoTags() throws {
        let intel = ImageSummary(id: "sha256:intel", repoTags: ["alpine:intel"], size: 8, created: 1, containers: 1, platforms: [Self.both.platforms[1]])
        let group = try #require(ImageGrouping.rows([Self.both, intel], grouped: true).first)
        #expect(group.isGroup)
        #expect(group.size == 17)
        #expect(group.usedBy == 2)
    }

    @Test func runUsesTheChosenTagAndVersion() {
        #expect(ImageRunForm.arguments(name: "", reference: "alpine:3.22", platform: nil) == ["run", "--detach", "--", "alpine:3.22"])
        #expect(ImageRunForm.arguments(name: "web", reference: "alpine:3.22", platform: Self.both.platforms[1])
            == ["run", "--detach", "--name", "web", "--platform", "linux/amd64", "--", "alpine:3.22"])
    }

    @Test func oneTagIsOneRow() {
        #expect(ImageGrouping.rows([Self.both], grouped: true).map(\.title) == ["alpine:3.22"])
    }

    @Test func aFailedRunSaysWhyInPlainWords() {
        let taken = """
        docker: Error response from daemon: Container "d786" holds the name "/web"; that name is already in use. Choose a different name.

        Run 'docker run --help' for more information
        """
        #expect(DockerFailure.run(taken, code: 125, name: "web") == "Another container is already called web. Choose a different name.")
        #expect(DockerFailure.reason(taken)?.hasPrefix("Container \"d786\"") == true)
        #expect(DockerFailure.reason("a1: Pulling fs layer\nError response from daemon: no space left") == "no space left")
        #expect(DockerFailure.run("docker: Error response from daemon: Invalid container name (-2), only [a-zA-Z0-9][a-zA-Z0-9_.-] are allowed", code: 125, name: "-2")
            .hasPrefix("A container name starts with a letter or digit"))
        #expect(DockerFailure.run("\n", code: 7, name: "") == "Could not run the image (7).")
    }

    @Test func aMistypedPullSaysTheImageDoesNotExist() {
        let denied = """
        3.22: Pulling from alpin
        pull access denied for docker.io/library/alpin:3.22, repository does not exist or may require 'docker login'
        """
        #expect(DockerFailure.pull(denied, code: 1, image: "alpin:3.22")
            == "There is no public image called alpin:3.22. Check the name. If it is private, sign in with docker login first.")
        #expect(DockerFailure.pull("Error response from daemon: no space left", code: 1, image: "a") == "no space left")
        #expect(DockerFailure.pull("", code: 9, image: "a") == "Could not pull the image (9).")
    }

    @Test func anImageInUseNamesItsContainers() {
        #expect(DockerFailure.inUse("a:1", by: ["web"]) == "a:1 is in use by web. Delete that container first.")
        #expect(DockerFailure.inUse("a:1", by: ["db", "web"]) == "a:1 is in use by db and web. Delete those containers first.")
        #expect(DockerFailure.inUse("a:1", by: ["1", "2", "3", "4", "5"]) == "a:1 is in use by 1, 2, 3, and 2 more. Delete those containers first.")
    }

    @Test func aContainerThatEndedAtOnceIsNotShownAsStarted() {
        func outcome(_ state: String, _ status: String) -> ImageRunOutcome? {
            ImageRunOutcome(ContainerSummary(id: "c", names: ["/c"], image: "i", state: state, status: status, created: 0))
        }
        #expect(outcome("running", "Up 1 second") == nil)
        #expect(outcome("exited", "Exited (0) 1 second ago") == .finished)
        #expect(outcome("exited", "Exited (127) 1 second ago") == .failed(127))
    }
}
