import Foundation
import Testing
import NoodleModels
@testable import NoodleApp

/// The file tools stay inside the chat's folders; the web tool refuses private and plain-http hosts.
@Suite struct ModelToolFilesTests {
    /// A shared folder with one file, a sibling folder outside it, and a link that points out.
    private static func fixture() throws -> (folder: String, outside: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-tools-\(UUID().uuidString)").path
        let folder = root + "/Notes", outside = root + "/Secret"
        for path in [folder + "/Sub", outside] { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
        try "hello".write(toFile: folder + "/a.txt", atomically: true, encoding: .utf8)
        try "secret".write(toFile: outside + "/key.txt", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: folder + "/escape", withDestinationPath: outside)
        try FileManager.default.createSymbolicLink(atPath: folder + "/dangling", withDestinationPath: outside + "/new.txt")
        return (folder, outside)
    }

    private static func refuses(_ body: () throws -> Any) -> Bool { (try? body()) == nil }

    @Test func readsInsideTheFolder() throws {
        let (folder, _) = try Self.fixture()
        #expect(try ModelToolFiles.read("a.txt", folders: [folder]).text == "hello")
        #expect(try ModelToolFiles.read(folder + "/Sub/../a.txt", folders: [folder]).text == "hello")
        let listing = try ModelToolFiles.list("", folders: [folder])
        #expect(listing.name == "Notes" && listing.text.contains("Sub/") && listing.text.contains("a.txt"))
    }

    @Test func refusesEscapes() throws {
        let (folder, outside) = try Self.fixture()
        #expect(Self.refuses { try ModelToolFiles.read("../Secret/key.txt", folders: [folder]) })
        #expect(Self.refuses { try ModelToolFiles.read(outside + "/key.txt", folders: [folder]) })
        #expect(Self.refuses { try ModelToolFiles.read("escape/key.txt", folders: [folder]) })
        #expect(Self.refuses { try ModelToolFiles.list("escape", folders: [folder]) })
        #expect(Self.refuses { try ModelToolFiles.resolve("escape/new.txt", in: [folder], creating: true) })
        #expect(Self.refuses { try ModelToolFiles.resolve("dangling", in: [folder], creating: true) })
        #expect(Self.refuses { try ModelToolFiles.resolve("../Secret/new.txt", in: [folder], creating: true) })
        #expect(Self.refuses { try ModelToolFiles.read("a.txt", folders: []) })
        // A sibling whose name starts like the folder is still outside.
        #expect(Self.refuses { try ModelToolFiles.resolve(folder + "2/x.txt", in: [folder], creating: true) })
    }

    @Test func createsANewFileInside() throws {
        let (folder, _) = try Self.fixture()
        let target = try ModelToolFiles.resolve("Sub/new.txt", in: [folder], creating: true)
        #expect(target.path.hasSuffix("/Notes/Sub/new.txt") && target.folder == folder)
    }

    @Test func diffShowsChangedLines() {
        #expect(ModelToolFiles.diff(old: "a\nb\nc", new: "a\nB\nc") == "- b\n+ B")
        #expect(ModelToolFiles.diff(old: "a\nb\nc\nd", new: "A\nb\nc\nD") == "- a\n+ A\n- d\n+ D")
        // Swift calls U+037E and a semicolon equal; the person approving must see the change.
        let lookAlike = ModelToolFiles.diff(old: "a\nx;\nc", new: "a\nx\u{37E}\nc")
        #expect(Array(lookAlike.utf8) == Array("- x;\n+ x\u{37E}".utf8))
        #expect(ModelToolFiles.diff(old: "a\r\nb\r\n", new: "a\nb\n") == "Only the line endings change.")
        let big = (0..<20_000).map(String.init), started = ContinuousClock.now
        let rewrite = ModelToolFiles.diff(old: big.map { "a" + $0 }.joined(separator: "\n"), new: big.map { "b" + $0 }.joined(separator: "\n"))
        #expect(rewrite.contains("- a0") && rewrite.contains("+ b0") && started.duration(to: .now) < .seconds(2))
        #expect(ModelToolFiles.diff(old: nil, new: "x\ny") == "+ x\n+ y")
        #expect(ModelToolFiles.diff(old: "same", new: "same") == "No changes.")
        #expect(ModelToolFiles.diff(old: nil, new: "1\n2\n3\n4", limit: 2) == "+ 1\n+ 2\n…and 2 more lines")
    }

    @Test func webToolRefusesPrivateAndPlainHosts() async throws {
        for address in ["https://127.0.0.1/", "https://localhost/", "https://[::1]/", "https://169.254.169.254/latest", "http://1.1.1.1/"] {
            await #expect(throws: (any Error).self, "\(address)") { try await ModelWebPage.document(from: try #require(URL(string: address)), forModel: true) }
        }
    }
}
