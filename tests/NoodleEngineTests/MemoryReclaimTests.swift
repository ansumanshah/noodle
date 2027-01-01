import Foundation
import NoodleModels
import Testing

@testable import NoodleEngine
@testable import NoodleCLI

@Suite("MemoryReclaim")
struct MemoryReclaimTests {
    @Test func modelIsUnloadedOnlyWhenIdleLongEnough() {
        let now = Date()
        #expect(modelIdleLongEnough(lastRequest: now.addingTimeInterval(-90), now: now, idleSeconds: 60))
        #expect(!modelIdleLongEnough(lastRequest: now.addingTimeInterval(-5), now: now, idleSeconds: 60))
        #expect(!modelIdleLongEnough(lastRequest: nil, now: now, idleSeconds: 60))
    }

    @Test func runningContainerBlocksVMSleep() async {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        await engine.addRunningContainer("busy")
        #expect(await engine.sleepVMsIfIdle() == false)
    }

    @Test func planCountsOnlyWhatCanBeFreedAndSaysWhy() {
        var plan = MemoryReclaimPlan(model: "m", modelBytes: 3, modelBusy: false, vmBytes: 2)
        #expect(plan.freesModel == 3 && plan.freesVM == 2 && plan.notes.isEmpty)
        plan.containers = ["db", "web"]
        plan.modelBusy = true
        #expect(plan.freesModel == 0 && plan.freesVM == 0)
        #expect(plan.notes.count == 2 && plan.notes[1].contains("2 containers are running (db, web)"))
        plan.modelBusy = false
        plan.modelPinned = true
        #expect(plan.freesModel == 0 && plan.notes[0].contains("never unload"))
        // A sleeping VM has nothing to give back, so containers are not in the way.
        plan.vmBytes = nil
        #expect(plan.notes.count == 1)
    }

    @Test func unloadsOnlyTheModelThatWasAgreed() {
        let plan = MemoryReclaimPlan(model: "b", modelBytes: 3, vmBytes: 2)
        for (agreed, freed) in [("b", 3), ("a", 0), (nil, 0)] as [(String?, UInt64)] {
            var next = plan
            next.keepModel(unless: agreed)
            #expect(next.freesModel == freed && next.freesVM == 2, "\(agreed ?? "none")")
        }
    }

    @Test func namesEveryModelTheServerHolds() throws {
        let records = try JSONDecoder().decode([ModelRunner.Record].self, from: Data("""
            [{"id":"\(MLXServeLaunch.modelID("b"))","loaded":true},{"id":"\(MLXServeLaunch.modelID("a"))","loaded":true},
             {"id":"\(MLXServeLaunch.modelID("c"))","loaded":false},{"id":"unknown","loaded":true}]
            """.utf8))
        // "a" was set to never unload, and stopping the server for "b" would stop it too.
        #expect(loadedModels(active: "b", records: records, local: ["a", "b", "c"]) == ["b", "a", "unknown"])
    }

    @Test func reclaimJSONShape() throws {
        let freed = memoryReclaimJSON(modelUnloaded: true, vmSlept: false, freedBytes: 42)
        #expect(freed["modelUnloaded"] as? Bool == true)
        #expect(freed["vmSlept"] as? Bool == false)
        #expect(freed["freedBytes"] as? UInt64 == 42)
        #expect(memoryReclaimJSON(modelUnloaded: false, vmSlept: false, freedBytes: nil)["freedBytes"] is NSNull)
    }
}

private extension Engine {
    func addRunningContainer(_ id: String) {
        var container = ContainerRecord(id: id, name: id, created: Date(), image: "test", imageID: "test",
                                        config: ContainerConfig(), hostConfig: HostConfig())
        container.status = .running
        containers[id] = container
    }
}
