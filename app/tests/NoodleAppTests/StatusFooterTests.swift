import SwiftUI
import Testing
@testable import NoodleApp
import NoodleModels

@MainActor @Suite struct StatusFooterTests {
    @Test func aFreshMacShowsOnlyTheLinuxVM() {
        let chips = FooterState().chips
        #expect(chips.map(\.kind) == [.linuxVM])
        #expect(chips[0].state == "Offline" && !chips[0].running && chips[0].badge == nil && chips[0].text == nil)
        #expect(chips[0].label == "Linux VM" && chips[0].value == "Offline")
    }

    @Test func everyRuntimeThatExistsGetsAChipInOrder() {
        var s = FooterState()
        s.model = ("Qwen3 0.6B", .init(state: "Ready", running: true))
        s.linuxVM = .init(state: "Running", running: true)
        s.containers = 3
        s.vmMemoryUsed = 1 << 30
        s.vmMemoryLimit = 4 << 30
        s.macVM = .init(state: "Stopped")
        s.machines = 2
        s.machinesRunning = 1
        s.kubernetes = .init(state: "Running", running: true)
        s.runnersShown = true
        s.runnersOn = true
        s.runnerJobs = 1
        let chips = s.chips
        #expect(chips.map(\.kind) == [.model, .linuxVM, .macVM, .machines, .kubernetes, .runners])
        #expect(chips[0].text == "Qwen3 0.6B" && chips[0].state == "Ready" && chips[0].label == "Model server")
        #expect(chips[1].badge == 3 && chips[1].text == nil && chips[1].value == "Running, 3 containers, 1 GB / 4 GB")
        #expect(chips[2].badge == nil && chips[2].text == nil && chips[2].value == "Stopped")
        #expect(chips[3].badge == 1 && chips[3].value == "2 machines, 1 running" && chips[3].running)
        #expect(chips[1].words == "containers running" && chips[3].words == "machine running" && chips[4].words == "Kubernetes")
        #expect(chips[5].badge == 1 && chips[5].words == "job running")
        #expect(chips[5].text == "1 job" && chips[5].value == "1 job, Runners on")
    }

    @Test func singularsAndIdleRunners() {
        var s = FooterState()
        s.linuxVM = .init(state: "Running", running: true)
        s.containers = 1
        s.machines = 1
        s.runnersShown = true
        let chips = s.chips
        #expect(chips[0].badge == 1 && chips[0].value == "Running, 1 container")
        #expect(chips[1].badge == nil && chips[1].value == "1 machine, 0 running" && !chips[1].running && chips[1].words == "1 machine")
        #expect(chips[2].text == nil && chips[2].value == "Runners off" && !chips[2].running)
    }

    @Test func containerWordsNeverClaimContainersThatAreNotThere() {
        var s = FooterState()
        s.linuxVM = .init(state: "Running", running: true)
        #expect(s.chips[0].words == "no containers running")
        s.linuxVM = .init(state: "Sleeping")
        #expect(s.chips[0].words == "containers sleeping")
    }

    @Test func chipsOpenTheirPage() {
        #expect(FooterChip.Kind.linuxVM.route == .overview)
        #expect(FooterChip.Kind.macVM.route == .machines && FooterChip.Kind.machines.route == .machines)
        #expect(FooterChip.Kind.runners.route.mode == .runners && FooterChip.Kind.model.route.mode == .models)
    }

    /// Before the Models store exists the chip comes from `noodle model status --json`; a stopped server shows none.
    @Test func modelChipFromCLIStatus() {
        let ready = FooterState.modelServer(cli: LocalModelStatus(phase: .ready, model: "qwen3-0.6b"))
        #expect(ready?.name == "qwen3-0.6b" && ready?.1.running == true && ready?.1.state == "Ready")
        let starting = FooterState.modelServer(cli: LocalModelStatus(phase: .starting, model: "qwen3-0.6b"))
        #expect(starting?.1.busy == true && starting?.1.running == false)
        #expect(FooterState.modelServer(cli: LocalModelStatus(phase: .stopped)) == nil)
        #expect(FooterState.modelServer(cli: nil) == nil)
    }

    /// One footer in every mode: the same chips whichever mode is showing, never the Docker setup outside Containers.
    /// Which words survive a narrow window is layout, covered by the footer snapshots.
    @Test(arguments: [Route.chat, .overview, .runners]) func footerPerMode(_ route: Route) async {
        let env = await Fixture.loaded()
        env.nav.route = route
        ViewText(StatusFooter(env: env), "status-footer-\(route.rawValue)").expect(shows: ["1 job", "212 GB"], hides: ["Set Up Noodle"])
        env.connection.setupCompleted = false
        ViewText(StatusFooter(env: env), "status-footer-\(route.rawValue)-setup")
            .expect(shows: route == .overview ? ["Set Up Noodle"] : [], hides: route == .overview ? [] : ["Set Up Noodle"])
    }

    @Test func popoverShowsTheChipsRuntimeCard() {
        let env = Fixture.env()
        env.connection.phase = .down("Fixture")
        ViewText(FooterChipPopover(kind: .macVM, env: env) {}, "footer-popover-macos").expect(shows: ["macOS VM", "Open Machines"])
        ViewText(FooterChipPopover(kind: .machines, env: env) {}, "footer-popover-machines").expect(shows: ["Linux machine"], hides: ["macOS VM"])
        // Refresh is gone from the cards; ⌘R in the View menu still refreshes.
        ViewText(FooterChipPopover(kind: .linuxVM, env: env) {}, "footer-popover-linux-vm")
            .expect(shows: ["Linux VM", "Docker CLI", "Open Overview"], hides: ["Refresh"])
    }

    /// Once the Models store exists its status wins over whatever the CLI last said.
    @Test func modelChipPrefersTheStoreOverTheCLI() throws {
        let env = Fixture.env()
        let store = try #require(ModelsPage.existingStore(demo: true))
        let cli = LocalModelStatus(phase: .ready, model: "from-the-cli")
        let chip = try #require(env.footerState(cliModel: cli).chips.first { $0.kind == .model })
        #expect(chip.text != "from-the-cli")
        #expect(chip.running == (store.status.phase == .ready))
    }

    @Test func statsFormatting() {
        #expect(HostStats.cpuText(12) == "12%")
        #expect(HostStats.cpuText(nil) == "—")
        #expect(HostStats.memoryText(used: 10_522_669_875, total: 17_179_869_184) == "9.8/16 GB")
        #expect(HostStats.memoryText(used: 0, total: 25_769_803_776) == "0.0/24 GB")
        #expect(HostStats.diskText(free: 212_000_000_000) == "212 GB")
        #expect(HostStats.demo.diskUsedShare.map { abs($0 - 0.571) < 0.001 } == true)
        #expect(HostStats(memoryUsed: 0, memoryTotal: 1, diskFree: 5, diskTotal: 0).diskUsedShare == nil)
        let full = (0..<HostStats.historyLength).map { $0 }
        #expect(HostStats.appending(99, to: full).count == HostStats.historyLength)
        #expect(HostStats.appending(99, to: full).first == 1 && HostStats.appending(99, to: full).last == 99)
        #expect(HostStats.demo.cpuHistory.count == HostStats.historyLength)
        #expect(HostStats.cpuPercent(from: [100, 100, 800, 0], to: [200, 150, 1050, 0]) == 38)
        #expect(HostStats.cpuPercent(from: [1, 1, 1, 1], to: [1, 1, 1, 1]) == nil)
        #expect(HostStats.cpuPercent(from: [], to: [1, 1, 1, 1]) == nil)
    }

    @Test func demoStatsAreFixedAndLiveStoreSamplesOnlyWhenVisible() async throws {
        #expect(HostStatsStore(dataPath: "/", demo: true).stats == .demo)
        let live = HostStatsStore(dataPath: "/", demo: false)
        #expect(live.stats == nil)
        live.setVisible(true)
        try await Task.sleep(for: .milliseconds(200))
        let sample = try #require(live.stats)
        #expect(sample.memoryTotal > 0 && sample.memoryUsed > 0 && sample.memoryUsed <= sample.memoryTotal)
        #expect(sample.diskFree ?? 0 > 0 && sample.diskTotal ?? 0 >= sample.diskFree ?? 0)
        #expect(sample.memoryHistory.count == 1)
        live.setVisible(false)
    }
}
