import Foundation
import Testing
@testable import NoodleRunners

@Suite struct RunnerQueueTests {
    @Test func onlyIdlePeersWithAllRequestedLabelsCountOnce() {
        func runner(_ name: String, busy: Bool = false, status: String = "online") -> [String: Any] {
            ["name": name, "status": status, "busy": busy, "labels": [["name": "noodle-macos"], ["name": "Xcode-27"]]]
        }
        let idle = IdleRunners([runner("noodle-macos-here"), runner("noodle-macos-peer"), runner("noodle-macos-peer"),
                                runner("noodle-macos-off", status: "offline"), runner("noodle-macos-busy", busy: true),
                                runner("other"), runner("noodle-linux-wrong")])
        let jobs = [["noodle-macos", "xcode-27"], ["noodle-macos"]]
        #expect(idle.matching(jobs, kind: .macos, excluding: ["noodle-macos-here"]) == 1)
        #expect(idle.matching([["noodle-macos", "xcode-26"]], kind: .macos, excluding: []) == 0)
    }

    @Test func onePollForPeersThenLocalFallbackWithoutExceedingCapacity() {
        var planner = RunnerPlanner()
        var demand = RunnerDemand(repo: "o/r", kind: .linux, queued: 3)
        demand.matchingPeers = 2
        let first = RunnerTick.plan([demand], runners: [], planner: &planner)
        #expect(first.awaitingPeer == [demand.key])
        #expect(first.starts[demand.key] == 1)
        let second = RunnerTick.plan([demand], runners: [], planner: &planner)
        #expect(second.awaitingPeer.isEmpty)
        #expect(second.starts[demand.key] == RunnerKind.linux.cap)
        demand.queued = 0
        _ = RunnerTick.plan([demand], runners: [], planner: &planner)
        demand.queued = 1
        let spares = ["idle-1", "idle-2"].map { RunnerSlot(name: $0, repo: "o/spare", kind: .linux, idle: true, age: 300) }
        let fresh = RunnerTick.plan([demand], runners: spares, planner: &planner)
        #expect(fresh.starts.isEmpty && fresh.evictions.isEmpty && fresh.awaitingPeer == [demand.key])
        let stale = RunnerTick.plan([demand], runners: spares, planner: &planner)
        #expect(stale.starts[demand.key] == 1 && stale.evictions.count == 1 && stale.awaitingPeer.isEmpty)
        demand.blocked = true
        #expect(RunnerTick.plan([demand], runners: [], planner: &planner).starts.isEmpty)
    }

    @Test func queueIsBackwardCompatibleAndExplainsTheWait() throws {
        var state = RunnerState()
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        #expect(try decoder.decode(RunnerState.self, from: encoder.encode(state)).queue == nil)
        let demand = RunnerDemand(repo: "a/b", kind: .macos, queued: 1)
        func reason(peer: Bool = false, started: Int = 0, active: Int = 0, refused: Bool = false) -> RunnerQueue {
            RunnerQueue(demand, peer: peer, started: started, active: active, refused: refused)
        }
        #expect(reason().reason == .checking)
        #expect(reason(active: 1).reason == .capacity)
        #expect(reason(started: 1, active: 1).reason == .local)
        #expect(reason(peer: true).reason == .peer)
        #expect(reason(refused: true).reason == .held)
        state.queue = [reason(active: 1)]
        #expect(try decoder.decode(RunnerState.self, from: encoder.encode(state)) == state)
    }
}
