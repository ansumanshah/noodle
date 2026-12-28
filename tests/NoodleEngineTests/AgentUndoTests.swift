import Foundation
import Testing
@testable import NoodleAgent

/// Undo of an applied run, on throwaway repositories. Each case is a way an undo could lose the person's own work.
@Suite struct AgentUndoTests {
    private final class Fixture {
        let root = testFolder.resolvingSymlinksInPath().appendingPathComponent("agent-undo-\(UUID().uuidString)")
        let id = "20261225-101500-a1b2"
        var repo: URL { root.appendingPathComponent("repo") }
        var store: AgentRunStore { AgentRunStore(noodleRoot: root.appendingPathComponent("home")) }

        init(git: Bool = true, status: AgentRunStatus = .succeeded, _ setUp: String) throws {
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            if git { try sh("git init -q") }
            try sh(setUp)
            if git { try sh("git add -A && git commit -qm start") }
            try store.create(id)
            try store.save(AgentRunMeta(id: id, folder: repo.path, task: "x", model: "m", budgetUSD: 1, timeoutSeconds: 1, cpus: 1, memoryMiB: 512,
                                        allowHosts: [], image: "i", status: status, startedAt: Date(timeIntervalSince1970: 0)))
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        @discardableResult func sh(_ command: String) throws -> String {
            let r = try AgentWorkspace.exec("/bin/sh", ["-c", "cd '\(repo.path)' || exit 99; " + command], environment: ["PATH": "/usr/bin:/bin", "HOME": root.path,
                "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"])
            #expect(r.code == 0, "\(command): \(r.out)")
            return r.out
        }
        /// Applies what `edit` does to a copy of the folder, as a run would.
        func apply(_ edit: String) throws {
            let work = AgentWorkspace(source: repo, work: root.appendingPathComponent("work"), scratch: root.appendingPathComponent("index"))
            let base = try work.prepare()
            _ = try AgentWorkspace.exec("/bin/sh", ["-c", "cd '\(work.work.path)' && " + edit])
            let patch = try work.diff(from: base, to: work.snapshot("after")).patch
            work.remove()
            try store.apply(patch, of: id)
        }
        func text(_ name: String) throws -> String { try String(contentsOf: repo.appendingPathComponent(name), encoding: .utf8) }
        func everything() throws -> String { try sh("git status --porcelain; git ls-files -s; for f in $(find . -name .git -prune -o -type f -print | sort); do echo $f; ls -l $f | cut -c1-10; cat $f; done") }
    }

    @Test func everythingComesBackExactly() throws {
        let f = try Fixture(status: .budgetExceeded, "printf 'a\\n' > a; printf 'gone\\n' > gone; printf 'move\\n1\\n2\\n3\\n' > old; printf 'x' > run; printf 'k\\n' > keep")
        try f.sh("printf 'mine\\n' >> keep; printf 'staged\\n' > s; git add s")
        let before = try f.everything()
        let edit = "printf 'b\\n' > a; rm gone; mkdir sub; mv old sub/new; chmod +x run; printf 'n\\n' > 'sub/new file'; printf 'too\\n' >> keep"
        try f.apply(edit)
        #expect(try f.text("a") == "b\n" && f.store.load(f.id).status == .applied)
        #expect(throws: AgentError.self) { try f.store.apply(Data(), of: f.id) }
        #expect(try f.store.undo(f.id).isEmpty)
        #expect(try f.everything() == before)
        #expect(!FileManager.default.fileExists(atPath: f.repo.appendingPathComponent("sub").path))
        #expect(try f.store.load(f.id).status == .budgetExceeded)
        try f.apply(edit)
        #expect(try f.text("a") == "b\n")
    }

    @Test func laterEditsStayAndTheSamePlaceIsRefused() throws {
        // Repeated blocks: git's own reverse apply would rewrite block 1.
        let block = "job:\\n  a: 1\\n  b: 2\\n  c: 3\\n  on: %s\\n  d: 4\\n  e: 5\\n"
        let f = try Fixture("printf '\(block)\(block)\(block)' true false false > c.yml")
        try f.apply("awk '/on:/{n++; if(n==3){sub(/false/,\"true\")}}1' c.yml > t && mv t c.yml")
        let applied = try f.text("c.yml")
        let third = try #require(applied.range(of: "on: true", options: .backwards))
        let mine = applied.replacingCharacters(in: third, with: "on: maybe")
        try mine.write(to: f.repo.appendingPathComponent("c.yml"), atomically: false, encoding: .utf8)
        #expect(throws: AgentError.self) { try f.store.undo(f.id) }
        #expect(try f.text("c.yml") == mine)
        // An edit at the top is no reason to refuse.
        try ("# mine\n" + applied).write(to: f.repo.appendingPathComponent("c.yml"), atomically: false, encoding: .utf8)
        try f.store.undo(f.id)
        #expect(try f.text("c.yml") == "# mine\n" + applied.replacingCharacters(in: third, with: "on: false"))
        #expect(try f.sh("git diff --cached --name-only").isEmpty)
    }

    @Test func onlyWhatApplyStagedIsUnstaged() throws {
        let f = try Fixture("mkdir -p app/i; printf 'p\\n' > app/i/p.ts; printf 'a\\n' > a; printf 'b\\n' > b")
        try f.sh("printf 'two\\n' > a; git add a; printf 'one\\n' > a")
        let before = try f.everything()
        try f.apply("printf 'two\\n' > a; printf 'B\\n' > b; mkdir 'app/[i]'; printf 'n\\n' > 'app/[i]/p.ts'")
        try f.store.undo(f.id)
        #expect(try f.everything() == before)
        try f.apply("printf 'B\\n' > b")
        try f.sh("printf 'c\\nd\\n' >> b; git add b; printf 'B\\n' > b")
        #expect(try f.store.undo(f.id) == ["b"])
        #expect(try f.text("b") == "b\n")
    }

    @Test func aFailureHalfwayPutsEveryFileBack() throws {
        let f = try Fixture(git: false, "mkdir ro; printf 'f\\n1\\n2\\n' > ro/f; printf 'a\\n' > a")
        defer { _ = try? f.sh("chmod 755 ro") }
        try f.apply("mv ro/f g; printf 'x\\n' > ro/x; printf 'b\\n' > a")
        try f.sh("chmod 555 ro")
        #expect(throws: AgentError.self) { try f.store.undo(f.id) }
        #expect(try f.text("g") == "f\n1\n2\n" && f.text("a") == "b\n" && f.store.load(f.id).status == .applied)
        try f.sh("chmod 755 ro")
        try f.store.undo(f.id)
        #expect(try f.text("ro/f") == "f\n1\n2\n" && f.text("a") == "a\n")
    }

    @Test func aRunWhoseChangesAreAlreadyGoneIsNotAppliedAnyMore() throws {
        let f = try Fixture("printf 'a\\n' > a")
        try f.apply("printf 'b\\n' > a")
        try f.sh("git checkout -q HEAD -- a")
        try f.store.undo(f.id)
        #expect(try f.store.load(f.id).status == .succeeded && f.text("a") == "a\n")
        #expect(throws: AgentError.self) { try f.store.undo(f.id) }
    }

    @Test func aConflictNamesTheFilesInTheWay() {
        let one = AgentPatchPlace.conflict("error: patch failed: cart.js:1\nerror: cart.js: patch does not apply\n")
        #expect(one.hasPrefix("cart.js changed in your folder") && one.contains("Nothing was changed"))
        #expect(AgentPatchPlace.conflict("error: a: b.txt: already exists in working directory").hasPrefix("a: b.txt changed"))
        #expect(AgentPatchPlace.conflict("error: corrupt patch at line 3").contains("corrupt patch at line 3"))
        let many = (1...5).map { "error: \($0).js: patch does not apply" }.joined(separator: "\n")
        #expect(AgentPatchPlace.conflict(many).hasPrefix("1.js, 2.js, 3.js and 2 more changed"))
    }
}
