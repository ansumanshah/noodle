import Testing
@testable import NoodleApp

@Suite struct ImageGroupingTests {
    // nginx:1.27 and nginx:latest are one image; app shares an image with mirror.local:5000/app.
    static let images = [
        ImageSummary(id: "sha256:aaaa111122223333", repoTags: ["nginx:1.27", "nginx:latest"], size: 100, created: 30, containers: 2),
        ImageSummary(id: "sha256:bbbb111122223333", repoTags: ["nginx:1.25"], size: 90, created: 10, containers: 1),
        ImageSummary(id: "sha256:cccc111122223333", repoTags: ["app:dev", "mirror.local:5000/app:dev"], size: 50, created: 20),
        ImageSummary(id: "sha256:dddd111122223333", repoTags: ["alpine:3.22"], size: 8, created: 5),
        ImageSummary(id: "sha256:eeee111122223333", repoTags: [], size: 7, created: 4),
        ImageSummary(id: "sha256:ffff111122223333", repoTags: ["<none>:<none>"], size: 6, created: 3),
    ]

    @Test func repositoryIgnoresARegistryPort() {
        #expect(ImageGrouping.repository("nginx:1.27") == "nginx")
        #expect(ImageGrouping.repository("mirror.local:5000/app:dev") == "mirror.local:5000/app")
        #expect(ImageGrouping.repository("mirror.local:5000/app") == "mirror.local:5000/app")
    }

    @Test func groupsTagsAndCountsEachImageOnce() throws {
        let rows = ImageGrouping.rows(Self.images, grouped: true)
        #expect(rows.map(\.title) == ["alpine:3.22", "app:dev", "mirror.local:5000/app:dev", "nginx", "eeee11112222", "ffff11112222"])
        let nginx = try #require(rows.first { $0.isGroup })
        #expect(nginx.tags.map(\.title) == ["nginx:1.27", "nginx:latest", "nginx:1.25"])
        #expect(nginx.tags.allSatisfy { $0.nested })
        #expect(nginx.size == 190)
        #expect(nginx.usedBy == 3)
        #expect(nginx.created == 30)
    }

    @Test func imageInTwoRepositoriesAppearsUnderBoth() {
        let rows = ImageGrouping.rows(Self.images, grouped: true)
        let shared = rows.filter { $0.image?.id == "sha256:cccc111122223333" }
        #expect(shared.map(\.id) == ["app:dev", "mirror.local:5000/app:dev"])
    }

    @Test func untaggedImagesShowShortIDsLast() {
        for grouped in [true, false] {
            let rows = ImageGrouping.rows(Self.images, grouped: grouped)
            #expect(rows.suffix(2).map(\.title) == ["eeee11112222", "ffff11112222"])
            #expect(rows.suffix(2).map(\.id) == ["sha256:eeee111122223333", "sha256:ffff111122223333"])
        }
    }

    @Test func ungroupedListsEveryTag() {
        let rows = ImageGrouping.rows(Self.images, grouped: false)
        #expect(rows.count == 8)
        #expect(!rows.contains { $0.isGroup })
    }

    @Test func expandingShowsTagsUnderTheirRepository() {
        let rows = ImageGrouping.rows(Self.images, grouped: true)
        #expect(ImageGrouping.visible(rows, expanded: []).count == 6)
        let open = ImageGrouping.visible(rows, expanded: ["repository nginx"])
        #expect(open.map(\.id).prefix(6) == ["alpine:3.22", "app:dev", "mirror.local:5000/app:dev", "repository nginx", "nginx:1.27", "nginx:latest"])
    }

    @Test func selectedRepositoryStandsForItsTags() {
        let rows = ImageGrouping.rows(Self.images, grouped: true)
        #expect(ImageGrouping.tagIDs(["repository nginx", "nginx:latest", "alpine:3.22"], in: rows)
            == ["alpine:3.22", "nginx:1.27", "nginx:latest", "nginx:1.25"])
        #expect(ImageGrouping.image(for: "nginx:1.25", in: rows)?.id == "sha256:bbbb111122223333")
    }

    @Test func searchKeepsMatchingTagsOrAWholeRepository() {
        let rows = ImageGrouping.rows(Self.images, grouped: true)
        let byTag = ImageGrouping.filter(rows, query: "1.25")
        #expect(byTag.map(\.id) == ["repository nginx"])
        #expect(byTag.first?.tags.map(\.id) == ["nginx:1.25"])
        #expect(ImageGrouping.filter(rows, query: "nginx").first?.tags.count == 3)
        #expect(ImageGrouping.filter(rows, query: "eeee").map(\.id) == ["sha256:eeee111122223333"])
    }

    @Test func collapsingDropsHiddenTagsAndGoneIDsFromTheSelection() {
        let rows = ImageGrouping.rows(Self.images, grouped: true)
        let picked: Set = ["nginx:1.25", "alpine:3.22", "gone:1"]
        #expect(ImageGrouping.shown(picked, in: rows, expanded: ["repository nginx"]) == ["nginx:1.25", "alpine:3.22"])
        let collapsed = ImageGrouping.shown(picked, in: rows, expanded: [])
        #expect(collapsed == ["alpine:3.22"])
        #expect(ImageGrouping.tagIDs(collapsed, in: rows) == ["alpine:3.22"])
        // Switching grouping off leaves no repository ids behind.
        #expect(ImageGrouping.shown(["repository nginx", "nginx:1.25"], in: ImageGrouping.rows(Self.images, grouped: false), expanded: []) == ["nginx:1.25"])
    }
}
