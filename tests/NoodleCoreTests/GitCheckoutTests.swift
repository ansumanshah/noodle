import Foundation
import Testing
@testable import NoodleCore

@Suite struct GitCheckoutTests {
    @Test func linkedWorktreeAndOptIn() throws {
        let top = FileManager.default.temporaryDirectory.appendingPathComponent("gitcheckout-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: top) }
        func write(_ path: String, _ text: String) throws {
            let url = top.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write("My Shop/.git/HEAD", "ref: refs/heads/main\n")
        try write("My Shop/.git/config", "[core]\n\tbare = false\n")
        try write("My Shop/.git/worktrees/fix1/HEAD", "ref: refs/heads/agent/fix\n")
        try write("My Shop/.git/worktrees/fix1/commondir", "../..\n")
        try write("trees/fix/.git", "gitdir: \(top.path)/My Shop/.git/worktrees/fix1\n")
        try write("trees/fix/sub/compose.yaml", "")

        let main = try #require(GitCheckout(directory: top.path + "/My Shop"))
        #expect(main.worktree == nil && main.projectName == "my-shop" && !main.movesTakenPorts)
        let linked = try #require(GitCheckout(directory: top.path + "/trees/fix/sub"))
        #expect(linked.worktree == "fix1" && linked.branch == "agent/fix" && linked.projectName == "my-shop-fix1")
        #expect(linked.commonDirectory == main.commonDirectory && linked.root == top.path + "/trees/fix")

        try write("My Shop/.git/config", "[noodle]\n\tports = auto\n")
        #expect(linked.movesTakenPorts)
        #expect(GitCheckout(directory: top.path + "/gone") == nil)
    }
}
