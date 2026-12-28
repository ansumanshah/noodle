import Foundation
import NoodleCore
import Testing

@Suite struct DebugShellTests {
    private func target(running: Bool = true, paused: Bool = false, host: String = "{}", labels: String = "null") throws -> DebugShell.Target {
        let json = #"{"Id":"abc123","Name":"/web","State":{"Running":\#(running),"Paused":\#(paused)},"HostConfig":\#(host),"Config":{"Labels":\#(labels)}}"#
        return try JSONDecoder().decode(DebugShell.Target.self, from: Data(json.utf8))
    }

    @Test func theHelperJoinsProcessesAndNetworkAndIsRemovedOnExit() throws {
        let args = try target().arguments(helper: "h")
        for pair in [["--pid", "container:abc123"], ["--network", "container:abc123"], ["--name", "h"], ["--cap-add", "SYS_PTRACE"]] {
            let at = try #require(args.firstIndex(of: pair[0]))
            #expect(args[at + 1] == pair[1])
        }
        #expect(args.starts(with: ["run", "--rm", "-it"]) && !args.contains("--privileged") && !args.contains("--security-opt"))
        #expect(try target().arguments(helper: "h", terminal: false).contains("-i"))
    }

    @Test func theFirstLineSaysWhatAChangeDoes() throws {
        #expect(try target().opening.contains("under /proc/1/root. A change there is a real change to web."))
        let readOnly = try target(host: #"{"ReadonlyRootfs":true}"#).opening
        #expect(readOnly.contains("web is read-only") && !readOnly.contains("real change"))
        #expect(try target().helperName().hasPrefix("debug-shell-web-"))
    }

    @Test func theHelperRunsInTheSameVMAsItsContainer() throws {
        #expect(try target(host: #"{"Privileged":true}"#).arguments(helper: "h").contains("--privileged"))
        let unconfined = try target(host: #"{"Privileged":false,"SecurityOpt":["seccomp:unconfined"]}"#).arguments(helper: "h")
        #expect(unconfined.contains("seccomp=unconfined") && unconfined.contains("SYS_PTRACE") && !unconfined.contains("--privileged"))
    }

    @Test func itSaysWhyNoDebugShellCanOpen() throws {
        #expect(try target().refusal == nil)
        #expect(try target(running: false).refusal?.contains("web is not running") == true)
        #expect(try target(paused: true).refusal?.contains("paused") == true)
        #expect(try target(host: #"{"PidMode":"container:0123456789abcdef"}"#).refusal?.contains("0123456789ab") == true)
        #expect(try target(labels: #"{"dev.getnoodle.egress":""}"#).refusal?.contains("egress policy") == true)
    }

    @Test func onlyAMissingShellCountsAsNoShell() {
        let missing = #"exec: "sh": executable file not found in $PATH"#
        #expect(DebugShell.isMissing(output: missing + "\r\n", exitCode: 127))
        #expect(!DebugShell.isMissing(output: missing, exitCode: 0))
        #expect(!DebugShell.isMissing(output: "sh: curl: not found", exitCode: 127))
        #expect(!DebugShell.isMissing(output: #"exec: "bash": executable file not found in $PATH"#, exitCode: 127))
    }
}
