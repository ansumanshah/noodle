import Foundation
import Testing
@testable import NoodleCLI

/// The copy `noodle try` starts must share nothing with the project, and its verdicts must be right.
@Suite struct TryProjectTests {
    typealias Spec = [String: Any]

    /// A project folder with a file in `data`, and a real folder outside it that a link in the project leads to.
    private func withFolders(_ work: (_ project: String, _ outside: String) throws -> Void) throws {
        let base = testFolder.appendingPathComponent("noodle-try-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        for name in ["shop/data", "shop/we$ird", "outside"] {
            try FileManager.default.createDirectory(at: base.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(atPath: base.path + "/shop/linked", withDestinationPath: base.path + "/outside")
        try work(base.path + "/shop", base.path + "/outside")
    }

    private func project(_ services: Spec, folder: String = "/nowhere", copy: String? = "/copy", _ more: Spec = [:]) -> TryProject {
        TryProject(config: more.merging(["name": "shop", "services": services]) { $1 }, name: "t", folder: folder, copy: copy)
    }

    private func spec(_ project: TryProject, _ service: String) throws -> Spec {
        try #require((project.model["services"] as? [String: Spec])?[service])
    }

    private func bind(_ source: String) -> Spec { ["type": "bind", "source": source, "target": "/x"] }

    @Test func olderComposeCanReadTheFile() throws {
        let file = try project(["web": ["build": ["context": "/shop"], "volumes": [bind("/data")]]]).composeFile()
        #expect(!String(decoding: file, as: UTF8.self).contains(#"\/"#))
    }

    @Test func namesPortsVolumesAndNetworksAreTheTrialsOwn() throws {
        let trial = project([
            "web": ["image": "nginx", "container_name": "shop-web", "networks": ["front": NSNull()], "profiles": ["dev"],
                    "ports": [["target": 80, "published": "8080", "protocol": "tcp"]]] as Spec,
        ], ["volumes": ["data": ["name": "shop_data", "external": true, "driver_opts": ["device": "/Users/me/db"]] as Spec],
            "networks": ["front": ["name": "shop_front", "external": true, "internal": true] as Spec]])
        let web = try spec(trial, "web")
        #expect(web["container_name"] == nil && web["profiles"] == nil)
        // Others that call it by its container name still find it.
        #expect(((web["networks"] as? Spec)?["front"] as? Spec)?["aliases"] as? [String] == ["shop-web"])
        let port = try #require((web["ports"] as? [Spec])?.first)
        #expect(port["published"] == nil && port["host_ip"] as? String == "127.0.0.1" && port["target"] as? Int == 80)
        #expect((trial.model["volumes"] as? [String: Spec])?["data"]?.isEmpty == true)
        #expect((trial.model["networks"] as? [String: Spec])?["front"]?.keys.sorted() == ["internal"])
    }

    @Test func theProjectsFilesAreClonedAndNothingOutsideIsWritten() throws {
        try withFolders { folder, outside in
            let sources = ["\(folder)/data", "\(folder)/linked", outside, "\(folder)/we$$ird", "\(folder)/new", "\(outside)/missing", "/var/run/docker.sock"]
            let trial = project(["web": ["image": "a", "volumes": sources.map(bind)] as Spec], folder: folder)
            let mounts = try #require(try spec(trial, "web")["volumes"] as? [Spec])
            #expect(mounts.map { $0["source"] as? String } == ["/copy/data", "\(folder)/linked", outside, "/copy/we$$ird", "/copy/new"])
            #expect(mounts.map { $0["read_only"] as? Bool } == [nil, true, true, nil, nil])
            #expect(trial.limited == ["web"] && trial.notes.count == 4)
        }
    }

    @Test func withoutACloneTheProjectFolderIsReadOnly() throws {
        try withFolders { folder, _ in
            let trial = project(["web": ["image": "a", "volumes": [bind("\(folder)/data")]] as Spec], folder: folder, copy: nil)
            let readOnly = try (spec(trial, "web")["volumes"] as? [Spec])?.first?["read_only"] as? Bool
            #expect(readOnly == true)
        }
    }

    @Test func containersOutsideTheProjectAreNotReached() throws {
        let trial = project(["a": ["image": "x", "network_mode": "container:real", "pid": "container:real", "ipc": "service:b",
                                   "volumes_from": ["container:real-db:rw", "b"]] as Spec, "b": ["image": "x"]])
        let a = try spec(trial, "a")
        #expect(a["network_mode"] == nil && a["pid"] == nil && a["ipc"] as? String == "service:b" && a["volumes_from"] as? [String] == ["b"])
        #expect(trial.limited == ["a"])
    }

    @Test func builtImagesStayInTheTrialAndOthersStillFindThem() throws {
        let trial = project([
            "base": ["image": "shop/base", "build": ["context": "/n", "dockerfile_inline": "FROM alpine", "tags": ["shop:prod"],
                                                   "cache_to": ["type=registry,ref=me/app"]] as Spec] as Spec,
            "web": ["build": ["context": "/n", "dockerfile_inline": "FROM --platform=linux/arm64 shop/base AS run"] as Spec],
            "job": ["image": "shop/base:latest"],
        ])
        let build = try #require(try spec(trial, "base")["build"] as? Spec)
        #expect(build["tags"] == nil && build["cache_to"] == nil && build["additional_contexts"] == nil)
        let baseImage = try spec(trial, "base")["image"] as? String
        #expect(baseImage == "t-base")
        let jobImage = try spec(trial, "job")["image"] as? String
        #expect(jobImage == "t-base")
        let contexts = try (spec(trial, "web")["build"] as? Spec)?["additional_contexts"] as? [String: String]
        #expect(contexts == ["shop/base": "service:base"])
    }

    @Test func restartsAreKeptWithAnEndAndServicesWithoutContainersAreSkipped() throws {
        let trial = project(["always": ["image": "x", "restart": "always"], "once": ["image": "x"],
                             "off": ["image": "x", "scale": 0] as Spec, "none": ["image": "x", "deploy": ["replicas": 0]] as Spec,
                             "swarm": ["image": "x", "deploy": ["restart_policy": ["condition": "any"]]] as Spec])
        #expect(trial.services == ["always", "once", "swarm"])
        let policies = try ["always", "once", "swarm"].map { try spec(trial, $0)["restart"] as? String }
        #expect(policies == ["on-failure:8", "no", "on-failure:8"])
    }

    @Test func servicesThatCannotStartTakeTheirDependentsAlongAndLeaveAValidProject() throws {
        var trial = project(["db": ["image": "x"], "side": ["image": "x", "network_mode": "service:db"], "far": ["image": "x", "volumes_from": ["side:ro"]] as Spec,
                             "web": ["image": "x", "links": ["db:database", "cache"], "depends_on": ["db": Spec(), "cache": Spec()]] as Spec, "cache": ["image": "x"]])
        let errors = trial.leaveOut(["db": "no such image"])
        #expect(errors.keys.sorted() == ["db", "far", "side"] && errors["far"]?.contains("side") == true)
        #expect((trial.model["services"] as? Spec)?.keys.sorted() == ["cache", "web"])
        let links = try spec(trial, "web")["links"] as? [String]
        #expect(links == ["cache"])
        let needed = try (spec(trial, "web")["depends_on"] as? Spec)?.keys.sorted()
        #expect(needed == ["cache"])
        #expect(trial.services.count == 5)
    }

    @Test func theProjectFolderIsWhereComposeLooks() throws {
        try withFolders { folder, _ in
            #expect(TryFolder.projectFolder(from: folder, files: ["deploy/compose.yaml"], environment: [:]) == folder + "/deploy")
            try "services: {}".write(toFile: folder + "/compose.yaml", atomically: true, encoding: .utf8)
            #expect(TryFolder.projectFolder(from: folder + "/data", files: [], environment: [:]) == folder)
            try "A=1\nCOMPOSE_FILE=data/a.yaml:b.yaml\n".write(toFile: folder + "/.env", atomically: true, encoding: .utf8)
            #expect(TryFolder.projectFolder(from: folder, files: [], environment: [:]) == folder + "/data")
        }
    }

    @Test(arguments: [
        ("running", "Up 3 minutes (healthy)", TryState.healthy), ("running", "Up 3 minutes", .running),
        ("running", "Up 2 seconds (health: starting)", .starting), ("running", "Up 3 minutes (unhealthy)", .unhealthy),
        ("exited", "Exited (0) 2 hours ago", .done), ("exited", "Exited (137) 2 hours ago", .failed(137)),
        ("restarting", "Restarting (1) 4 seconds ago", .restarting), ("created", "Created", .missing),
    ])
    func statesReadTheContainerList(_ state: String, _ status: String, _ expected: TryState) {
        #expect(TryState(state: state, status: status) == expected)
    }

    @Test func verdictsCompareWithTheOtherEngine() {
        #expect(TryVerdict(there: .healthy, here: .healthy) == .same && TryVerdict(there: .failed(1), here: .failed(1)) == .same)
        #expect(TryVerdict(there: .healthy, here: .failed(1)) == .failed && TryVerdict(there: nil, here: .missing) == .failed)
        #expect(TryVerdict(there: .running, here: .done) == .different && TryVerdict(there: .unhealthy, here: .healthy) == .different)
        #expect(TryVerdict(there: .failed(1), here: .failed(2)) == .different)
        #expect(TryVerdict(there: nil, here: .running) == .works)
        #expect(TryVerdict(there: .healthy, here: .failed(1), limited: true) == .unclear)
        #expect(TryVerdict(there: .healthy, here: .healthy, limited: true) == .same)
    }

    @Test func aLongStepCountsItsSecondsOnOneRow() {
        #expect(TryProgress.line("Building web", seconds: 1) == "Building web…")
        #expect(TryProgress.line("Building web", seconds: 35) == "Building web… 35 s")
        #expect(TryProgress.line(String(repeating: "x", count: 200), seconds: 5).count < 80)
        #expect(TryProgress.waiting(for: []) == "Checking that they stay up")
        #expect(TryProgress.waiting(for: ["db", "web"]) == "Waiting for db, web")
    }

    @Test func aRepeatedLogLineIsShownOnce() {
        #expect(TryProgress.collapsed("start\nwaiting\nwaiting\nwaiting\nend") == "start\nwaiting (3 times)\nend")
    }

    @Test func aFolderWithoutAProjectSaysWhatToDo() {
        #expect(TrialRun.unreadable("no configuration file provided: not found", folder: "/x").contains("no Compose file in /x"))
        #expect(TrialRun.unreadable("required variable KEY is missing", folder: "/x").hasSuffix("required variable KEY is missing"))
    }

    @Test func theOnlyReasonIsKeptWhenItNamesTheTrial() {
        let network = "failed to create network noodle-try-ab12_default: no free address"
        #expect(tryLastLines(" Network noodle-try-ab12_default Creating\n\(network)", trial: "noodle-try-ab12") == network)
        #expect(tryLastLines(" Image noodle-try-ab12-web Building\nexit code: 2", trial: "noodle-try-ab12") == "exit code: 2")
        #expect(tryLastLines(" Image noodle-try-ab12-web Building", trial: "noodle-try-ab12") == " Image noodle-try-ab12-web Building")
    }

    @Test func anUnhealthyServiceSaysWhatItsCheckPrinted() {
        func container(_ status: String, _ log: [[String: Any]]) -> [String: Any] { ["State": ["Health": ["Status": status, "Log": log]]] }
        #expect(healthCheckOutput(container("unhealthy", [["ExitCode": 1, "Output": "curl: (7) refused\n"]])) == "health check: curl: (7) refused")
        #expect(healthCheckOutput(container("unhealthy", [["ExitCode": 3, "Output": ""]])) == "health check: exited with 3")
        #expect(healthCheckOutput(container("unhealthy", [["ExitCode": 1, "Output": "1\r\n2\r\n3\r\n\u{1B}]0;title\u{7}4\r\n"]])) == "health check: 2\n3\n]0;title4")
        #expect(healthCheckOutput(container("healthy", [["ExitCode": 1, "Output": "x"]])) == nil && healthCheckOutput([:]) == nil)
    }
}
