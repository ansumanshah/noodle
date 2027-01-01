import Foundation
import SwiftUI
import Testing

@testable import NoodleApp

extension RenderTests {
    @MainActor @Suite struct FreeMemoryTests {
        private func panel(_ plan: FreeMemoryPlan?, confirming: FreeMemoryPlan? = nil, failed: Bool = false) -> FreeMemoryPanel {
            FreeMemoryPanel(plan: plan, failed: failed, total: 16 << 30, used: 10 << 30, free: { _, _ in "" }, confirming: confirming)
        }

        @Test func saysWhatEachButtonFrees() {
            var plan = FreeMemoryPlan(model: "gemma4", modelBytes: 3 << 30, vmBytes: 1 << 30)
            #expect(plan.now == 4 << 30 && plan.withContainers == 0)
            #expect(plan.modelArguments == ["--only-model", "gemma4"])
            plan.containers = ["web", "postgres"]
            #expect(plan.now == 3 << 30 && plan.withContainers == 4 << 30)
            ViewText(panel(plan), "free-memory").expect(shows: ["6 GB of 16 GB", "Free 3 GB", "Stop Containers and Free 4 GB", "2 running containers"])
            ViewText(panel(plan, confirming: plan), "free-memory-confirm").expect(shows: ["web, postgres", "unloads gemma4", "Nothing is deleted", "Cancel"], hides: ["Free 3 GB"])
            // The list being confirmed stays as it was shown when a newer reading differs.
            var newer = plan
            newer.containers = ["ci"]
            ViewText(panel(newer, confirming: plan), "free-memory-confirm-frozen").expect(shows: ["web, postgres"], hides: ["ci"])
            plan.modelBusy = true
            #expect(plan.now == 0)
            // A model shown as staying is neither named nor unloaded, however long stopping takes.
            #expect(!plan.unloadsModel && plan.modelArguments == ["--keep-model"])
            ViewText(panel(plan, confirming: plan), "free-memory-confirm-busy").expect(shows: ["web, postgres"], hides: ["unloads"])
            plan.modelBusy = false
            plan.modelPinned = true
            #expect(plan.now == 0)
            ViewText(panel(plan), "free-memory-pinned").expect(shows: ["never unload"], hides: ["In use a moment ago"])
        }

        @Test func aFailedReadingIsNotNothingToFree() {
            ViewText(panel(nil, failed: true), "free-memory-failed").expect(shows: ["read what Noodle is using"], hides: ["asleep"])
        }

        @Test func stopsOnlyTheContainersThePersonAgreedTo() async throws {
            let containers = ContainersModel(service: DemoDocker(mode: .normal))
            try await containers.refresh()
            let running = containers.items.filter(\.isRunning).map(\.id)
            try #require(running.count > 1)
            #expect(await FreeMemoryLive.stop(Array(running.dropLast()), in: containers)?.contains("Nothing was stopped") == true)
            #expect(containers.runningCount == running.count)
            // An old error is not this action's.
            containers.actionError = "an earlier start failed"
            #expect(await FreeMemoryLive.stop(running, in: containers) == nil)
            #expect(containers.runningCount == 0)
        }

        @Test func leavesAContainerThatStartsWhileOthersStop() async throws {
            let service = DemoDocker(mode: .normal), containers = ContainersModel(service: service)
            try await containers.refresh()
            let late = try #require(containers.items.first { $0.project == "shop" && !$0.isRunning }).id
            let agreed = containers.items.filter(\.isRunning)
            try #require(agreed.contains { ($0.project ?? "shop") < "shop" }, "an earlier project must still be stopping")
            async let stopped = FreeMemoryLive.stop(agreed.map(\.id), in: containers)
            while containers.pending.isEmpty { await Task.yield() }
            try await service.start(late)
            #expect(await stopped == nil)
            try await containers.refresh()
            #expect(containers.items.filter(\.isRunning).map(\.id) == [late])
        }

        @Test func namesAContainerAnotherActionKeptRunning() async throws {
            let containers = ContainersModel(service: DemoDocker(mode: .normal))
            try await containers.refresh()
            let running = containers.items.filter(\.isRunning)
            // In the project that stops first, so its restart is still under way then.
            let project = try #require(running.compactMap(\.project).min()), busy = try #require(running.first { $0.project == project })
            async let restarting: Void = containers.perform(.restart, ids: [busy.id])
            while containers.pending.isEmpty { await Task.yield() }
            #expect(await FreeMemoryLive.stop(running.map(\.id), in: containers)?.contains(busy.name) == true)
            await restarting
        }

        @Test func nothingToFreeShowsNoButton() {
            ViewText(panel(FreeMemoryPlan()), "free-memory-empty").expect(shows: ["the Linux VM is asleep"], hides: ["Stop Containers"])
        }

        @Test func namesOnlyBigApps() {
            let apps = [200, 900, 400].enumerated().map { FreeMemoryPlan.App(id: Int32($0), name: "a\($1)", bytes: UInt64($1) << 20) }
            #expect(FreeMemoryPlan.biggest(apps).map(\.name) == ["a900", "a400"])
        }

        @Test func readsTheCommandsOutput() throws {
            let json = #"{"schemaVersion":1,"modelBusy":false,"modelPinned":false,"vmBytes":5,"containers":["db"],"containerIDs":["a1"]}"#
            let plan = try JSONDecoder().decode(FreeMemoryPlan.self, from: Data(json.utf8))
            #expect(plan.vmBytes == 5 && plan.containers == ["db"] && plan.containerIDs == ["a1"] && plan.model == nil)
        }

        @Test func panelIsNotBlank() async {
            let r = await RenderHarness.render(panel(.demo), name: "free-memory-panel", size: CGSize(width: 260, height: 360), compositeAppKitControls: false)
            #expect(r.inkRatio > 0.02, "blank: \(r.png.path)")
        }
    }
}
