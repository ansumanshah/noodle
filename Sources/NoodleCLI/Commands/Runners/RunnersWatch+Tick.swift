import Darwin
import Foundation
import NoodleCore
import NoodleRunners

/// How long a runner of a repo that is not polled may be refused before it is ended here alone.
private let unpolledGiveUp: TimeInterval = 15 * 60

extension RunnersHelper {
    /// Finished runners: remove their folder, then note which job they took.
    /// Children that exited are taken once so each is ended and counted exactly once, even if more die during the slow calls.
    /// The age is taken now: end() and the job lookup can take many seconds.
    func reapFinished() {
        let api = api
        let finished = children.filter { !$0.process.isRunning }.map { ($0, RunnerClock.now() - $0.started) }
        for (child, seconds) in finished {
            end(child, api: api)
            let (repoName, runnerName, since) = (child.repo, child.name, child.startedAt)
            var lookup = RunnerExit.Job.unknown
            // try? would flatten "no job" and "lookup failed" into one nil, so keep the Result.
            if case .success(let found) = Result(catching: { try blocking({ try await api.job(repoName, ranOn: runnerName, since: since) }) }) {
                lookup = found == nil ? .none : .took
                if let job = found { recordJob(job, of: child, seconds: seconds) }
            }
            crashes.ended(RunnerExit(kind: child.kind, repo: child.repo, name: child.name, seconds: seconds,
                                     status: child.process.isRunning ? SIGKILL : child.process.terminationStatus, stopped: child.stopped, job: lookup,
                                     lastLine: lastLogLine(child)))
        }
        if !finished.isEmpty {
            let gone = Set(finished.map { ObjectIdentifier($0.0) })
            children.removeAll { gone.contains(ObjectIdentifier($0)) }
            runnerStore.pruneLogs(running: Set(children.map { $0.name + ".log" }))
        }
    }

    private func recordJob(_ job: RunnerJob, of child: RunnerChild, seconds: TimeInterval) {
        let at = Date()
        state.lastJobs[child.repo] = RunnerLastJob(name: job.name, url: job.url, conclusion: job.conclusion, at: at)
        state.record(RunnerJobRecord(repo: child.repo, name: job.name, url: job.url, conclusion: job.conclusion, at: at, kind: child.kind,
                                     seconds: job.seconds ?? Int(seconds), log: child.name + ".log", failedStep: job.failedStep))
        lastJobEnd[child.repo + "|" + child.kind.rawValue] = RunnerClock.now()
    }

    /// Runners deleted unused leave now: nothing to look up, and they must not show as running. One GitHub listed idle
    /// registered, which is a working start: it clears a failure streak as a deliberate stop does (`RunnerExit.isSuccess`).
    func reapUnused() {
        guard children.contains(where: \.unused) else { return }
        for c in children where c.unused && c.idle {
            crashes.ended(RunnerExit(kind: c.kind, repo: c.repo, name: c.name, seconds: RunnerClock.now() - c.started,
                                     status: c.process.isRunning ? SIGKILL : c.process.terminationStatus, stopped: true, job: .none, lastLine: nil))
        }
        children.removeAll(where: \.unused)
        runnerStore.pruneLogs(running: Set(children.map { $0.name + ".log" }))
    }

    /// A public repo is checked only when it would get a runner; a refusal drops its starts and their evictions.
    /// True when `failed` says nothing more should be asked this tick.
    func checkVisibility(_ plan: inout RunnerTickPlan, demands: [RunnerDemand], polled: [String: RunnerRepo], _ tick: RunnersHelperTick) -> Bool {
        for repo in Set(plan.starts.keys.compactMap { k in demands.first { $0.key == k }?.repo }).sorted() {
            guard let r = polled[repo] else { continue }
            do {
                let isPrivate: (String) throws -> Bool = { [api] r in try blocking { try await api.isPrivate(r) } }
                guard let why = try visibility.refusal(r, isPrivate: isPrivate) else { continue }
                tick.note(why)
            } catch {
                if failed(error, repo: repo, tick) { return true }
            }
            for d in demands where d.repo == repo { plan.starts[d.key] = nil; planner.forget(key: d.key) }
            plan.evictions.removeAll { e in demands.contains { $0.repo == repo && $0.key == e.forKey } }
        }
        return false
    }

    /// A paused, removed or skipped repo is not polled: its runners still end once unused, at most once a minute.
    /// True when `failed` says nothing more should be asked this tick.
    func endUnpolled(polled: Set<String>, _ tick: RunnersHelperTick) -> Bool {
        for child in children where polled.contains(child.repo) { child.refusedSince = nil }
        for child in children where !stopping() && child.live && !polled.contains(child.repo)
            && RunnerClock.now() - child.started > idleTimeout && RunnerClock.now() - child.lastEndTry > 60 {
            child.lastEndTry = RunnerClock.now()
            do {
                if try endUnused(child, api: api) { continue }
                let since = child.refusedSince ?? RunnerClock.now()
                child.refusedSince = since
                // Refused this long (no access, a 403): a repo this Mac cannot reach cannot give it a job either, so end
                // it here; GitHub drops the offline registration on its own. The finished sweep reaps it next tick.
                if RunnerClock.now() - since > unpolledGiveUp { end(child, api: api) }
            } catch {
                if failed(error, repo: child.repo, tick) { return true }
            }
        }
        return false
    }

    /// One repo's demand per kind this tick. Also learns which of its runners GitHub lists idle and ends those unused too long.
    func gather(_ repo: RunnerRepo, warm: Set<RunnerKind>, _ tick: RunnersHelperTick) throws -> [RunnerDemand] {
        let name = repo.repo
        let stop = shouldStop
        let jobs = try blocking { [api] in try await api.queuedJobs(name, stop: stop) }
        var queued: [RunnerKind: [[String]]] = [:]
        for job in jobs {
            if let kind = RunnerLabels.kind(forJobLabels: job.labels, xcodeMajor: xcode), repo.kinds.contains(kind) {
                queued[kind, default: []].append(job.labels)
            } else if let why = RunnerLabels.refusal(forJobLabels: job.labels, repo: repo.repo, macosAllowed: repo.macos, xcodeMajor: xcode) {
                // Repeated reasons collapse in note(): one line per repo and reason.
                tick.note(why)
            }
        }
        let mine = children.filter { $0.repo == repo.repo && $0.live }
        let wantsWarm = repo.kinds.contains { k in warm.contains(k) && !mine.contains { $0.kind == k } }
        var idle: IdleRunners?
        if !queued.isEmpty || !mine.isEmpty || wantsWarm {
            let available = try blocking { [api] in try await api.idleRunners(name) }
            idle = available
            for child in mine { child.idle = available.names.contains(child.name) }
            // A runner nobody gave a job to ends after a while, so it neither lingers nor holds the Mac awake.
            for child in mine where child.idle && RunnerClock.now() - child.started > idleTimeout { _ = try endUnused(child, api: api) }
        }
        var demands: [RunnerDemand] = []
        for kind in RunnerKind.allCases where repo.kinds.contains(kind) {
            let own = mine.filter { $0.kind == kind && $0.live }
            // Cover is only our own live runners: an idle runner of another Mac, or one ended just above, takes nothing.
            let covered = own.filter { $0.idle || RunnerClock.now() - $0.started < RunnerTick.settle }.count
            let waiting = queued[kind] ?? []
            var d = RunnerDemand(repo: repo.repo, kind: kind, queued: waiting.count, warm: warm.contains(kind) && own.isEmpty,
                                 covered: covered, own: own.count)
            if own.isEmpty, !waiting.isEmpty {
                d.matchingPeers = idle?.matching(waiting, kind: kind, excluding: Set(mine.map(\.name))) ?? 0
            }
            // Held back, but still shown to the planner: its two-poll count starts over and its runners stay.
            if d.queued > 0 || d.warm { d.blocked = blockReason(for: kind, repo: repo, tick) }
            demands.append(d)
        }
        return demands
    }

    /// True (after noting why) when a runner of this kind must not start now. The full visibility check runs before a start.
    private func blockReason(for kind: RunnerKind, repo: RunnerRepo, _ tick: RunnersHelperTick) -> Bool {
        if kind == .linux, !ping() {
            tick.note("The Noodle engine is not running; Linux jobs wait. Run `noodle start`.")
        } else if kind == .linux, let why = RunnerCache.missingRoot(runnerStore.cacheRoot()) {
            tick.note(why)
        } else if let why = crashes.paused(kind) {
            tick.note("\(repo.repo): \(why)")
        } else if let why = visibility.knownRefusal(repo) {
            tick.note(why)
        } else if kind == .macos, let why = vmBlock() {
            tick.note(why)
        } else {
            return false
        }
        return true
    }

    /// Why a throwaway VM cannot start now. A runner already booting from the base does not hold the base's lock.
    private func vmBlock() -> String? {
        if let vmError { return vmError }
        guard let vm else { return nil }
        do { try RunnerVM.check(base: vm.baseURL); return nil } catch { return error.localizedDescription }
    }

    func startRunners(_ count: Int, _ kind: RunnerKind, repo: String, _ tick: RunnersHelperTick) throws {
        for _ in 0..<count where !stopping() {
            // Asked again here: an earlier repo's failed start this tick may have paused this kind.
            if let why = crashes.paused(kind) { tick.note("\(repo): \(why)"); return }
            // Never the host when the VM setting cannot be read.
            if kind == .macos, let vmError { tick.note("\(repo): \(vmError)"); return }
            do { try preflight(kind, vm: vm) } catch is MacRunnerDownload.Pending {
                tick.note("\(repo): downloading the macOS runner; jobs start once it is in place.")
                return
            } catch {
                tick.note("\(repo): cannot start a \(kind.rawValue) runner: \(error.localizedDescription)")
                crashes.failedToStart(kind, repo: repo, reason: error.localizedDescription)
                return
            }
            let name = kind.prefix + String(UUID().uuidString.prefix(8)).lowercased()
            let labels = RunnerLabels.labels(for: kind, xcodeMajor: xcode)
            let jit = try blocking { [api] in try await api.jitConfig(repo, name: name, labels: labels) }
            do {
                let child = try spawn(kind, repo: repo, name: name, jit: jit.config, vm: vm)
                child.runnerID = jit.id
                children.append(child)
                // Saved now, not at the end of the tick, so `runners clean` and `cache clear` see the new runner.
                var now = state
                now.running = children.map(\.name)
                now.runningRepos = children.map(\.repo)
                runnerStore.saveState(now)
            } catch {
                if let id = jit.id { _ = try? blocking { [api] in await api.deleteRunner(repo, id: id) } }
                tick.note("\(repo): cannot start a \(kind.rawValue) runner: \(error.localizedDescription)")
                crashes.failedToStart(kind, repo: repo, reason: error.localizedDescription)
                return
            }
        }
    }
}
