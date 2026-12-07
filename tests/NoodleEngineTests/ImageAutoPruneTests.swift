import Foundation
import Testing

@testable import NoodleCore
@testable import NoodleEngine

@Suite("ImageAutoPrune")
struct ImageAutoPruneTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86400) }

    @Test func onlyImagesUnusedForTheWholeWindowAreStale() {
        let plan = Engine.staleImages(ids: ["old", "recent", "new", "held"],
                                      stamps: ["old": ago(8), "recent": ago(6.9), "held": ago(30), "gone": ago(30)],
                                      inUse: ["held"], now: now, days: 7)
        #expect(plan.stale == ["old"])
        // First sight and an image with a container both start a fresh window; a removed image's stamp is dropped.
        #expect(plan.stamps == ["old": ago(8), "recent": ago(6.9), "new": now, "held": now])
    }

    @Test func settingIsOffUnlessAPositiveNumberOfDaysIsStored() throws {
        #expect(try JSONDecoder().decode(VMSettings.self, from: Data("{}".utf8)).imagePruneDays == nil)
        let on = try JSONDecoder().decode(VMSettings.self, from: Data(#"{"image_prune_days":7}"#.utf8))
        #expect(on.imagePruneDays == 7)
        #expect(VMSettings.defaults().keepingFileManagedValues(from: on).imagePruneDays == 7)
    }

    @Test func checkRunsOnceADayAndDoesNothingWhenOff() async {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        await engine.pruneUnusedImagesIfDue(now: now)
        #expect(await engine.lastImagePruneCheck == now)
        await engine.pruneUnusedImagesIfDue(now: now.addingTimeInterval(3600))
        #expect(await engine.lastImagePruneCheck == now)
        #expect(await engine.imageLastUsed.isEmpty)
    }
}
