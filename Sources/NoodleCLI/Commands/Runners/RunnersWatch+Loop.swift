import Darwin
import Foundation
import NoodleCore
import NoodleRunners

/// What one tick learned: one line per problem, in repo order, so the text does not flip between repos from tick to tick.
final class RunnersHelperTick {
    private(set) var messages: [String] = []
    /// GitHub rejected the saved sign-in too many times: the helper stops.
    var gaveUp = false
    /// An account-wide failure (sign-in, rate limit, network): no deletes or starts this tick.
    var aborted = false

    func note(_ message: String?) {
        if let message, !messages.contains(message) { messages.append(message) }
    }

    var summary: String? { messages.isEmpty ? nil : messages.joined(separator: "\n") }
}

/// The macOS and Linux runner helper: polls GitHub for queued jobs, starts runners to match and ends them when unused.
final class RunnersHelper {
    let api: GitHubRunnersAPI
    let tokens = TokenCache()
    let terminated = StopFlag()
    let awake = AwakeGuard(api: IOKitAssertions())
    let shouldStop: @Sendable () -> Bool
    let fileManager = FileManager.default

    /// Read again every few minutes, so a new or switched Xcode is seen without restarting the helper.
    var hostXcode = selectedXcodeMajor() ?? nil
    /// Set when macOS jobs run in throwaway VMs; read every tick.
    var vm: RunnerVMSettings?
    /// Why the VM setting could not be read. macOS jobs then wait rather than run on the host.
    var vmError: String?
    var xcode: String? { vm != nil || vmError != nil ? vm?.xcode : hostXcode }
    var xcodeReadAt = RunnerClock.now()
    var children: [RunnerChild] = []
    var backoff = RunnerBackoff()
    var resume = -TimeInterval.infinity
    var planner = RunnerPlanner()
    /// RunnerClock, as every interval below.
    var lastJobEnd: [String: TimeInterval] = [:]
    var knownRepos: [RunnerRepo] = []
    var repoSkip: [String: (until: TimeInterval, message: String)] = [:]
    var health = RunnerHealthGate()
    var heldText: String?
    var state = RunnerState()
    private var queue: [RunnerQueue] = []
    var visibility = RunnerVisibility()
    var crashes: RunnerCrashGuard
    var message: String?

    init() {
        let tokens = tokens
        api = GitHubRunnersAPI { tokens.current() }
        let terminated = terminated
        let stopMarker = runnerStore.stopMarker.path
        shouldStop = { terminated.set || FileManager.default.fileExists(atPath: stopMarker) }
        let saved = runnerStore.state()
        state.lastJobs = saved.lastJobs
        state.history = saved.history
        crashes = RunnerCrashGuard(restoring: saved.startFailures)
    }

    func stopping() -> Bool { shouldStop() }

    func run() {
        _ = setsid()
        // docker may exit before it reads the JIT config from its stdin; the write must fail, not kill the helper.
        signal(SIGPIPE, SIG_IGN)
        guard let lock = runnerStore.acquireLock() else { return }
        defer { DataFolderCopy.unlock(lock) }
        sweep()
        // The helper ends its runners cleanly instead of being killed.
        let signals = StopSignals([SIGTERM, SIGINT]) { [terminated] _ in terminated.set = true }
        // Keep the sources alive to the end: SIGTERM and SIGINT are ignored, so without them launchctl bootout needs SIGKILL.
        defer { signals.cancel() }
        while !stopping() {
            guard tick() else { return }
            let until = RunnerClock.now() + 10
            // A runner that just ended has the run's next job queued behind it: poll now, not up to 10 s later.
            // The tick reaps every ended runner, so this cannot spin.
            while RunnerClock.now() < until, !stopping(), !children.contains(where: { !$0.process.isRunning }) {
                Thread.sleep(forTimeInterval: 1)
            }
        }
        shutDown()
    }

    /// One pass. False when the helper stopped itself for a rejected sign-in and must not publish or shut down again.
    private func tick() -> Bool {
        queue.removeAll(keepingCapacity: true)
        tokens.retryIfMissing()
        // The job limit first, so the finished sweep below looks its job up in this tick.
        for child in children where child.live && RunnerClock.now() - child.started > jobTimeout {
            end(child, api: api, stopped: false)
        }
        // Finished runners: remove their folder, then note which job they took.
        reapFinished()
        // Runners count as busy until GitHub says idle in this tick. In a back-off or with no sign-in nothing is
        // polled, so the Mac stays awake rather than sleeping through a job it cannot see.
        children.forEach { $0.idle = false }
        if RunnerClock.now() >= resume, tokens.current() == nil {
            // Without a token private repos answer 404, which reads like a deleted repo.
            message = "No GitHub sign-in found. Sign in under Settings and turn on \"Also use for git clone and runners\"."
            heldText = nil  // nothing starts without a sign-in, so an old hold would only mislead
        } else if RunnerClock.now() >= resume {
            guard poll() else { return false }
        }
        publish(message)
        return true
    }

    /// Polls every enabled repo, plans runners for what is queued, then starts and ends them. False when stopped for sign-in.
    private func poll() -> Bool {
        refreshXcode()
        do { vm = try runnerStore.vmSettings(); vmError = nil } catch { vm = nil; vmError = error.localizedDescription }
        let hold = health.check(SystemRunnerHealth())
        let linuxHold = hold == nil ? health.checkLinux(SystemRunnerHealth()) : nil
        heldText = (hold ?? linuxHold)?.text
        let tick = RunnersHelperTick()
        // An unreadable list keeps the last good one, so a bad edit does not stop running repos.
        do { knownRepos = try runnerStore.loadRepos() } catch { tick.note(error.localizedDescription) }
        api.keepCaches(repos: Set(knownRepos.filter(\.isEnabled).map(\.repo)))
        // Gather every repo first, then decide once for all of them.
        var (demands, polled) = gatherAll(tick)
        if tick.gaveUp { stopForSignIn(); return false }
        if !tick.aborted { tick.aborted = endUnpolled(polled: Set(polled.keys), tick) }
        if !tick.aborted, !stopping() {
            // Low disk or memory: start nothing new; queued jobs stay on GitHub and running jobs are left alone.
            if let active = hold ?? linuxHold {
                for i in demands.indices where active.blocks(demands[i].kind) && (demands[i].queued > 0 || demands[i].warm) { demands[i].blocked = true }
            }
            planAndStart(demands, polled: polled, tick)
        }
        if tick.gaveUp { stopForSignIn(); return false }
        reapUnused()
        message = tick.summary
        return true
    }

    private func refreshXcode() {
        guard RunnerClock.now() - xcodeReadAt > Toolchains.refreshSeconds else { return }
        if let read = selectedXcodeMajor() { hostXcode = read }  // a failed read keeps the last answer
        xcodeReadAt = RunnerClock.now()
    }

    private func gatherAll(_ tick: RunnersHelperTick) -> ([RunnerDemand], [String: RunnerRepo]) {
        var demands: [RunnerDemand] = [], polled: [String: RunnerRepo] = [:]
        for repo in knownRepos where repo.isEnabled {
            if stopping() { break }
            if let skip = repoSkip[repo.repo], RunnerClock.now() < skip.until { tick.note(skip.message); continue }
            repoSkip[repo.repo] = nil
            do {
                let warm = Set(RunnerKind.allCases.filter {
                    // No VM waits ready: it would hold memory and one of Apple's two macOS guests.
                    if $0 == .macos, vm != nil { return false }
                    return lastJobEnd[repo.repo + "|" + $0.rawValue].map { RunnerClock.now() - $0 < idleTimeout } ?? false
                })
                demands += try gather(repo, warm: warm, tick)
                polled[repo.repo] = repo
                backoff.success()
            } catch {
                if failed(error, repo: repo.repo, tick) { tick.aborted = true; break }
            }
        }
        return (demands, polled)
    }

    private func planAndStart(_ demands: [RunnerDemand], polled: [String: RunnerRepo], _ tick: RunnersHelperTick) {
        let slots = children.filter(\.live).map {
            RunnerSlot(name: $0.name, repo: $0.repo, kind: $0.kind, idle: $0.idle, age: RunnerClock.now() - $0.started)
        }
        var plan = RunnerTick.plan(demands, runners: slots, planner: &planner)
        let requested = plan.starts
        tick.aborted = checkVisibility(&plan, demands: demands, polled: polled, tick)
        _ = RunnerTick.evict(&plan) { e in
            guard !tick.aborted, !self.stopping(), let child = self.children.first(where: { $0.name == e.name }) else { return false }
            do { return try endUnused(child, api: self.api) } catch {
                if self.failed(error, repo: child.repo, tick) { tick.aborted = true }
                return false
            }
        }
        var started: [String: Int] = [:]
        for d in demands {
            guard !tick.aborted, let count = plan.starts[d.key], count > 0, polled[d.repo] != nil, !stopping() else { continue }
            let before = children.count
            defer {
                started[d.key] = children.count - before
                if children.count > before { planner.started(key: d.key) }
            }
            do {
                try startRunners(count, d.kind, repo: d.repo, tick)
            } catch {
                if failed(error, repo: d.repo, tick) { tick.aborted = true }
            }
        }
        guard !tick.aborted, !stopping() else { return }
        for d in demands where d.queued > 0 {
            let count = started[d.key] ?? 0
            let active = children.filter { $0.live && $0.kind == d.kind }.count
            queue.append(RunnerQueue(d, peer: plan.awaitingPeer.contains(d.key), started: count, active: active,
                                     refused: count < (requested[d.key] ?? 0) && active < d.kind.cap))
        }
    }

    /// Notes a failed GitHub call. True when nothing more should be asked this tick.
    func failed(_ error: Error, repo: String, _ tick: RunnersHelperTick) -> Bool {
        switch error {
        case RunnerAPIError.forbidden, RunnerAPIError.http:
            // This repo only (no admin access, deleted, renamed, a 5xx): the others keep polling and their runners.
            // Asked again after a minute, its message shown meanwhile.
            let m = "\(repo): \(error.localizedDescription)"
            tick.note(m)
            repoSkip[repo] = (RunnerClock.now() + 60, m)
            return false
        case let error as RunnerAPIError:
            if error == .unauthorized { tokens.forget(); api.clearCaches() }
            guard let wait = backoff.failure(error) else { tick.gaveUp = true; return true }
            if case .limited = error {
                tick.note("GitHub is limiting requests; waiting \(Int(wait)) s")
            } else if error == .unauthorized {
                tick.note("GitHub did not accept the sign-in; retrying")
            } else {
                tick.note("\(repo): \(error.localizedDescription)")
            }
            if wait > 10 || error == .unauthorized { resume = RunnerClock.now() + wait }
            return true
        default:
            tick.note(error.localizedDescription)
            return false
        }
    }

    private func publish(_ message: String?) {
        // A runner GitHub lists as idle has no job; any other, starting or not reported idle, counts.
        awake.update(activeJobs: children.filter { !$0.idle }.count)
        crashes.expire()
        state.startFailures = crashes.stored
        var next = state.publishing(message: message, running: children.map(\.name), runningRepos: children.map(\.repo),
                                    awake: awake.holding, hold: heldText)
        next.queue = queue.isEmpty ? nil : queue
        if next != state || !fileManager.fileExists(atPath: runnerStore.directory.appendingPathComponent("state.json").path) {
            state = next
            runnerStore.saveState(state)
        }
    }

    private func stopForSignIn() {
        state.queue = nil
        endAll(children, api: api)
        children = []
        awake.update(activeJobs: 0)
        state.running = []
        state.runningRepos = nil
        state.awake = false
        state.message = "Stopped: GitHub rejected the saved sign-in three times. Sign in again (the token needs the repo scope), then run `noodle runners start`."
        runnerStore.saveState(state)
    }

    /// The helper's last step: end every runner and leave a clean state.
    private func shutDown() {
        state.queue = nil
        MacRunnerDownload.shared.cancel()
        endAll(children, api: api)
        awake.update(activeJobs: 0)
        state.running = []
        state.runningRepos = nil
        state.awake = false
        state.message = nil
        state.hold = nil
        runnerStore.saveState(state)
        try? FileManager.default.removeItem(at: runnerStore.stopMarker)
    }
}

func runnersWatch() {
    RunnersHelper().run()
}
