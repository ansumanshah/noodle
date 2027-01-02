import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleRunners

private final class FakePower: PowerAssertions, @unchecked Sendable {
    var created = 0, released: [UInt32] = []
    func create() -> UInt32? { created += 1; return UInt32(created) }
    func release(_ id: UInt32) { released.append(id) }
}

@Suite(.serialized) struct RunnersTests {
    @Test func plainNoodleNeverLandsOnTheMac() {
        #expect(RunnerLabels.kind(forJobLabels: ["self-hosted", "noodle"], xcodeMajor: "26") == .linux)
        #expect(RunnerLabels.kind(forJobLabels: ["Self-Hosted", "Noodle", "linux", "arm64"], xcodeMajor: "26") == .linux)
        #expect(RunnerLabels.kind(forJobLabels: ["self-hosted", "noodle-macos"], xcodeMajor: "26") == .macos)
        #expect(RunnerLabels.kind(forJobLabels: ["self-hosted", "noodle-macos", "xcode-26"], xcodeMajor: "26") == .macos)
        #expect(RunnerLabels.kind(forJobLabels: ["self-hosted", "noodle-macos", "xcode-25"], xcodeMajor: "26") == nil)
        #expect(RunnerLabels.kind(forJobLabels: ["self-hosted", "noodle", "macos"], xcodeMajor: "26") == nil)
        #expect(RunnerLabels.kind(forJobLabels: ["self-hosted", "noodle", "noodle-macos"], xcodeMajor: "26") == nil)
        #expect(RunnerLabels.kind(forJobLabels: ["self-hosted"], xcodeMajor: "26") == nil)
        #expect(RunnerLabels.kind(forJobLabels: ["noodle-arc"], xcodeMajor: "26") == nil)
        #expect(!RunnerLabels.linux.contains("noodle-macos"))
        #expect(!RunnerLabels.macos(xcodeMajor: "26").contains("noodle"))
    }

    @Test func xcodeMajorAndCounts() {
        #expect(RunnerLabels.xcodeMajor(fromVersionOutput: "Xcode 26.1\nBuild version 17B55") == "26")
        #expect(RunnerLabels.xcodeMajor(fromVersionOutput: "error") == nil)
        #expect(RunnerLabels.startCount(queued: 3, covered: 1, alive: 0, kind: .linux) == 2)
        #expect(RunnerLabels.startCount(queued: 5, covered: 0, alive: 1, kind: .linux) == 1)
        #expect(RunnerLabels.startCount(queued: 2, covered: 2, alive: 0, kind: .macos) == 0)
        #expect(RunnerLabels.startCount(queued: 2, covered: 0, alive: 1, kind: .macos) == 0)
    }

    @Test func backoffGrowsAndAuthStops() {
        var b = RunnerBackoff()
        #expect(b.failure(.limited(retryAfter: nil)) == 60)
        #expect(b.failure(.limited(retryAfter: nil)) == 120)
        #expect(b.failure(.limited(retryAfter: 600)) == 600)
        b.success()
        #expect(b.failure(.limited(retryAfter: nil)) == 60)
        #expect(b.failure(.unauthorized) != nil)
        #expect(b.failure(.unauthorized) != nil)
        #expect(b.failure(.unauthorized) == nil)
    }

    @Test func credentialFillOutputIsParsed() {
        #expect(GitHubToken.parse(fillOutput: "protocol=https\nhost=github.com\nusername=u\npassword=abc\n") == "abc")
        #expect(GitHubToken.parse(fillOutput: "protocol=https\n") == nil)
        #expect(!GitHubToken.fillInput.contains("password"))
    }

    @Test func freshRepoStartsOnTheFirstPoll() {
        var planner = RunnerPlanner()
        #expect(planner.startCount(key: "o/r|linux", queued: 1, covered: 0, alive: 0, kind: .linux) == 0)
        var fresh = RunnerPlanner()
        #expect(fresh.startCount(key: "o/r|linux", queued: 1, covered: 0, alive: 0, kind: .linux, fresh: true) == 1)
    }

    @Test func jobsThisMacNeverTakesSayWhy() {
        #expect(RunnerLabels.refusal(forJobLabels: ["ubuntu-latest"], repo: "o/r", macosAllowed: false, xcodeMajor: nil) == nil)
        #expect(RunnerLabels.refusal(forJobLabels: ["self-hosted", "noodle"], repo: "o/r", macosAllowed: false, xcodeMajor: nil) == nil)
        #expect(RunnerLabels.refusal(forJobLabels: ["noodle-macos"], repo: "o/r", macosAllowed: false, xcodeMajor: "26")
            == "o/r: macOS jobs wait because this repo is not enabled for them. Run `noodle runners add o/r --macos`.")
        #expect(RunnerLabels.refusal(forJobLabels: ["noodle-macos", "xcode-26"], repo: "o/r", macosAllowed: true, xcodeMajor: "26") == nil)
        #expect(RunnerLabels.refusal(forJobLabels: ["noodle-macos", "xcode-25"], repo: "o/r", macosAllowed: true, xcodeMajor: "26")
            == "o/r: jobs asking for xcode-25 wait: this Mac has Xcode 26.")
        #expect(RunnerLabels.refusal(forJobLabels: ["noodle-macos", "xcode-26"], repo: "o/r", macosAllowed: true, xcodeMajor: nil)
            == "o/r: jobs asking for xcode-26 wait: this Mac has no Xcode selected.")
        #expect(RunnerLabels.refusal(forJobLabels: ["noodle", "gpu"], repo: "o/r", macosAllowed: false, xcodeMajor: nil)?
            .hasPrefix("o/r: jobs asking for gpu wait: Noodle's Linux runners have only ") == true)
    }

    @Test func aGapInTheQueueMakesTheNextShortfallWaitAPoll() {
        var planner = RunnerPlanner()
        _ = planner.startCount(key: "k", queued: 1, covered: 0, alive: 0, kind: .linux)
        #expect(planner.startCount(key: "k", queued: 1, covered: 0, alive: 0, kind: .linux) == 1)
        planner.forget(key: "k")
        #expect(planner.startCount(key: "k", queued: 1, covered: 0, alive: 0, kind: .linux) == 0)
    }

    @Test func startScriptLinksToolFoldersIntoTheCache() {
        #expect(RunnerPin.startScript.contains("ln -s /home/runner/.cache/home/$d ~/$d"))
        #expect(RunnerPin.startScript.contains(".bun .cargo"))
    }

    @Test func repoFromRemote() {
        #expect(RunnerStore.repo(fromRemote: "git@github.com:o/r.git\n") == "o/r")
        #expect(RunnerStore.repo(fromRemote: "https://github.com/o/r") == "o/r")
        #expect(RunnerStore.repo(fromRemote: "ssh://git@github.com/o/r.git") == "o/r")
        #expect(RunnerStore.repo(fromRemote: "https://gitlab.com/o/r.git") == nil)
        #expect(RunnerStore.repo(fromRemote: "https://github.com/o/r/extra") == nil)
    }

    @Test func repoNames() {
        #expect(RunnerStore.validRepo("acme/app"))
        #expect(!RunnerStore.validRepo("a/b/c") && !RunnerStore.validRepo("../x") && !RunnerStore.validRepo("a/") && !RunnerStore.validRepo("a b/c"))
    }

    @Test func workflowCheckFindings() {
        let yaml = """
        name: ci
        on: push
        jobs:
          app:
            runs-on: ubuntu-latest
            steps:
              - uses: actions/checkout@v4
              - run: xcodebuild -scheme App test
          lint:
            runs-on: macos-14
            steps:
              - run: npm test
          win:
            runs-on: windows-latest
            steps:
              - run: dir
          intel:
            runs-on: ubuntu-24.04
            steps:
              - run: docker run --platform linux/amd64 alpine true
          here:
            runs-on: [self-hosted, noodle]
            steps:
              - run: echo hi
          plain:
            runs-on: ubuntu-24.04
            steps:
              - run: make
          arc:
            runs-on: noodle-arc
            steps:
              - run: make
        """
        let found = Dictionary(uniqueKeysWithValues: WorkflowCheck.check(yaml: yaml, file: "ci.yml").map { ($0.job, $0) })
        #expect(found["app"]?.kind == .needsMacOS && found["app"]?.suggestion == "[self-hosted, noodle-macos]")
        #expect(found["lint"]?.kind == .macOSForNothing && found["lint"]?.suggestion == "[self-hosted, noodle]")
        #expect(found["win"]?.kind == .cannotRunHere && found["win"]?.suggestion == nil)
        #expect(found["intel"]?.kind == .cannotRunHere)
        #expect(found["here"]?.kind == .ready)
        #expect(found["plain"]?.kind == .hosted)
        #expect(found["arc"]?.kind == .other)
    }

    @Test func awakeGuardHoldsOneAssertionOnlyWhileJobsRun() {
        let power = FakePower()
        let guardian = AwakeGuard(api: power)
        guardian.update(activeJobs: 0)
        #expect(power.created == 0 && !guardian.holding)
        guardian.update(activeJobs: 1); guardian.update(activeJobs: 2); guardian.update(activeJobs: 1)
        #expect(power.created == 1 && guardian.holding && power.released.isEmpty)
        guardian.update(activeJobs: 0); guardian.update(activeJobs: 0)
        #expect(power.released == [1] && !guardian.holding)
        guardian.update(activeJobs: 1)
        #expect(power.created == 2)
    }

    @Test func dockerArgumentsCarryNoJitConfig() {
        let jit = "eyJTRUNSRVQ"
        let args = RunnerPin.dockerArguments(name: "noodle-linux-ab12", repo: "o/r")
        #expect(args.starts(with: ["run", "-i", "--rm", "--name", "noodle-linux-ab12"]))
        #expect(!args.contains("-e") && !args.joined(separator: " ").contains(jit))
        #expect(args.last == RunnerPin.startScript && RunnerPin.startScript.hasSuffix("exec ./run.sh"))
        #expect(args.contains("noodle-runner-cache-o_r:/home/runner/.cache"))
    }

    @Test func macJobsGetAScratchHomeAndNoSystemGitConfig() {
        let job = URL(fileURLWithPath: "/tmp/runners/work/noodle-macos-ab12")
        let env = RunnerPin.macJobEnvironment(jobDirectory: job, user: "me", path: "/usr/bin:/bin", tmp: "/tmp/", jit: "j")
        #expect(env["HOME"] == job.path + "/home")
        #expect(env["HOME"] != FileManager.default.homeDirectoryForCurrentUser.path)
        // SwiftPM and xcodebuild ignore HOME; without this they read the real home's caches.
        #expect(env["CFFIXED_USER_HOME"] == env["HOME"])
        #expect(env["GIT_CONFIG_NOSYSTEM"] == "1")
        #expect(env["PATH"] == "/usr/bin:/bin" && env["ACTIONS_RUNNER_INPUT_JITCONFIG"] == "j")
    }

}

@Suite struct RunnerCachePathTests {
    @Test func cachePathBindsTheRepoFolderAndWaitsWhileItIsMissing() throws {
        let root = testFolder.appendingPathComponent("runner-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RunnerStore(paths: NoodlePaths(root: root))
        #expect(store.cacheRoot() == nil)
        let caches = root.appendingPathComponent("caches").path
        try store.setCacheRoot(caches)
        #expect(store.cacheRoot() == caches)
        let args = RunnerPin.dockerArguments(name: "noodle-linux-ab12", repo: "o/r", cacheRoot: store.cacheRoot())
        #expect(args.contains("type=bind,src=\(caches)/o_r,dst=/home/runner/.cache") && !args.joined().contains("noodle-runner-cache-"))
        // The folder is not there yet (an unmounted drive): jobs wait, they never create it.
        #expect(RunnerCache.missingRoot(caches)?.contains("Linux jobs wait") == true)
        try FileManager.default.createDirectory(atPath: caches, withIntermediateDirectories: true)
        #expect(RunnerCache.missingRoot(caches) == nil && RunnerCache.missingRoot(nil) == nil)
        try store.setCacheRoot(nil)
        #expect(store.cacheRoot() == nil)
    }
}

@Suite struct RunnerFolderTests {
    @Test func jobFilesFollowTheChosenFolderAndNeverRecreateIt() throws {
        let fm = FileManager.default
        let root = testFolder.appendingPathComponent("runner-folder-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let store = RunnerStore(paths: NoodlePaths(root: root.appendingPathComponent("home")))
        #expect(store.folder() == nil && store.macDirectory == store.directory && store.missingFolder(.macos) == nil)
        let install = store.directory.appendingPathComponent("macos-runner-1.2.3")
        try fm.createDirectory(at: install, withIntermediateDirectories: true)

        let drive = root.appendingPathComponent("drive").path
        try fm.createDirectory(atPath: drive, withIntermediateDirectories: true)
        let folder = RunnerStore.folder(in: drive)
        #expect(folder == drive + "/noodle-runners" && RunnerStore.folder(in: folder) == folder)
        try store.setFolder(folder)
        #expect(store.workDirectory.path == folder + "/work" && store.cacheRoot() == folder + "/caches")
        #expect(store.installDirectories.map(\.lastPathComponent) == ["macos-runner-1.2.3"] && !fm.fileExists(atPath: install.path))
        #expect(store.missingFolder(.macos) == nil && store.missingFolder(.linux) == nil)
        #expect(store.logDirectory.path.hasPrefix(store.directory.path))

        // The drive goes away: both kinds of job wait, unless Linux caches have a place of their own.
        try fm.moveItem(atPath: drive, toPath: drive + "-away")
        let why = try #require(store.missingFolder(.macos))
        #expect(why.contains("jobs wait") && store.missingFolder(.linux) == why && RunnerNotes.shown(why) == why)
        try store.setCacheRoot(root.path)
        #expect(store.cacheRoot() == root.path && store.missingFolder(.linux) == nil)
        #expect(!fm.fileExists(atPath: drive))

        try fm.moveItem(atPath: drive + "-away", toPath: drive)
        try store.setFolder(nil)
        #expect(store.folder() == nil && fm.fileExists(atPath: install.path))
    }

    @Test func aFolderThisNoodleDidNotMakeIsRefused() throws {
        let fm = FileManager.default
        let root = testFolder.appendingPathComponent("runner-owner-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let one = RunnerStore(paths: NoodlePaths(root: root.appendingPathComponent("one"))), two = RunnerStore(paths: NoodlePaths(root: root.appendingPathComponent("two")))
        func drive(_ name: String) throws -> String {
            let url = root.appendingPathComponent(name); try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return RunnerStore.folder(in: url.path)
        }
        // Someone's own folder of that name, a link to one, and another Noodle's.
        let mine = try drive("mine"); try fm.createDirectory(atPath: mine + "/work/x", withIntermediateDirectories: true)
        #expect(throws: RunnerFolderError.notOurs(mine)) { try one.setFolder(mine) }
        let link = try drive("link"); try fm.createSymbolicLink(atPath: link, withDestinationPath: mine)
        #expect(throws: RunnerFolderError.notOurs(link)) { try one.setFolder(link) }
        let shared = try drive("shared"); try one.setFolder(shared)
        #expect(throws: RunnerFolderError.notOurs(shared)) { try two.setFolder(shared) }
        #expect(two.folder() == nil && one.folderReady && fm.fileExists(atPath: mine + "/work/x"))
        // Used before: fine to choose again.
        try one.setFolder(nil); try one.setFolder(shared)
        #expect(one.folderReady)
        // Swapped for a folder with no mark: jobs wait and nothing in it is touched.
        try fm.removeItem(atPath: shared); try fm.createDirectory(atPath: shared, withIntermediateDirectories: true)
        #expect(!one.folderReady && one.missingFolder(.macos) != nil)
        let inside = try drive("one/x")
        #expect(throws: RunnerFolderError.insideData(inside)) { try one.setFolder(inside) }
    }

    @Test func aCutOffCopyAndADifferentSpellingNeverLoseTheRunner() throws {
        let fm = FileManager.default
        let root = testFolder.appendingPathComponent("runner-copy-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let store = RunnerStore(paths: NoodlePaths(root: root.appendingPathComponent("home")))
        let drive = root.appendingPathComponent("Drive").path
        try fm.createDirectory(atPath: drive, withIntermediateDirectories: true)
        try fm.createDirectory(at: store.directory.appendingPathComponent("macos-runner-1/bin"), withIntermediateDirectories: true)
        let folder = RunnerStore.folder(in: drive)
        try store.setFolder(folder)
        try fm.createDirectory(atPath: folder + "/.download-1", withIntermediateDirectories: true)
        #expect(store.installDirectories.map(\.lastPathComponent) == ["macos-runner-1"])
        try store.setFolder(RunnerStore.folder(in: root.appendingPathComponent("drive").path))
        #expect(fm.fileExists(atPath: folder + "/macos-runner-1/bin"))
        // Linux caches deleted by hand come back; the runner folder itself never does.
        try fm.removeItem(atPath: folder + "/caches")
        #expect(store.missingFolder(.linux) == nil && fm.fileExists(atPath: folder + "/caches"))
    }

    @Test func cleanDeletesOnlyInsideNoodleOwnedFolders() {
        let home = URL(fileURLWithPath: "/h/runners"), folder = URL(fileURLWithPath: "/d/noodle-runners")
        func item(_ path: String) -> RunnerCleanItem { .init(tier: .leftovers, kind: .folder, ref: path) }
        let plan = RunnerCleanPlanner.plan(.init(root: home, folder: folder, items: [item("/d/noodle-runners/work/a"), item("/h/runners/work/b"), item("/d/mine")]), .init())
        #expect(plan.deletions.map(\.item.ref).sorted() == ["/d/noodle-runners/work/a", "/h/runners/work/b"])
        #expect(plan.skipped.map(\.item.ref) == ["/d/mine"])
    }
}
