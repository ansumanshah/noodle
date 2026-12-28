import Foundation
import Testing
@testable import NoodleEngine

/// Run options are followed, refused by name or reported. The check that nothing is created is in tests/e2e/security-and-limits.sh.
@Suite struct RunOptionSupportTests {
    private func hostConfig(_ json: String) throws -> HostConfig { try JSONDecoder().decode(HostConfig.self, from: Data(json.utf8)) }

    @Test(arguments: [
        #"{}"#, #"{"IpcMode":"","Runtime":"","MemorySwappiness":-1,"OomKillDisable":false,"MaskedPaths":null}"#,
        #"{"IpcMode":"shareable","CgroupnsMode":"private","UsernsMode":"host","Runtime":"runc","VolumeDriver":"local","PidMode":"container:web"}"#,
        #"{"UTSMode":"private","PidMode":"private","IpcMode":"private","Runtime":"oci"}"#,
        #"{"Privileged":true,"MaskedPaths":[],"ReadonlyPaths":[]}"#,
        #"{"SecurityOpt":["label:disable","apparmor=unconfined","seccomp:unconfined","no-new-privileges:true","seccomp=builtin"]}"#,
        #"{"MaskedPaths":["/proc/kcore"],"ReadonlyPaths":["/proc/sys"],"BlkioDeviceReadBps":[],"DeviceCgroupRules":[]}"#,
    ]) func ordinaryValuesPass(_ json: String) throws {
        let hc = try hostConfig(json)
        try Engine.refuseUnsupported(hc)
        #expect(Engine.discardedOptionWarnings(hc).isEmpty)
    }

    @Test func sharedMountPropagationIsReported() throws {
        let hc = try hostConfig(#"{"Binds":["/a:/b:ro,rslave"],"Mounts":[{"Type":"bind","Source":"/c","Target":"/d","BindOptions":{"Propagation":"rprivate"}}]}"#)
        #expect(Engine.discardedOptionWarnings(hc).count == 1)
    }

    @Test func bindModesAreReadOrRefused() throws {
        try Engine.validateBindModes([])
        try Engine.validateBindModes(["ro", "Z", "cached", "rprivate", "nosuid", "nodev", "rbind"])
        for typo in ["r0", "RO", "noexec", "U"] { #expect(throws: EngineError.self) { try Engine.validateBindModes(["z", typo]) } }
    }

    @Test func annotationsAreKeptAndWindowsLimitsReported() throws {
        let hc = try hostConfig(#"{"Annotations":{"team":"web"},"CpuPercent":50}"#)
        #expect(hc.Annotations == ["team": "web"])
        #expect(Engine.discardedOptionWarnings(hc).first?.contains("cpu_percent") == true)
    }

    @Test(arguments: [
        (#"{"IpcMode":"container:web"}"#, "--ipc=container:web"), (#"{"PidMode":"container:"}"#, "invalid PID mode"),
        (#"{"UsernsMode":"private"}"#, "--userns=private"), (#"{"DeviceCgroupRules":["c 1:3 mr"]}"#, "--device-cgroup-rule"), (#"{"CpuRealtimeRuntime":1000}"#, "--cpu-rt-runtime"),
        (#"{"BlkioWeightDevice":[{"Path":"/dev/vda","Weight":10}]}"#, "--blkio-weight-device"),
        (#"{"MaskedPaths":[],"ReadonlyPaths":[]}"#, "systempaths=unconfined"), (#"{"SecurityOpt":["seccomp={\"a\":\"b=c\"}"]}"#, "seccomp profile"),
        (#"{"SecurityOpt":["writable-cgroups=true"]}"#, "invalid --security-opt"),
    ]) func theRestIsRefusedByName(_ json: String, _ name: String) throws {
        let hc = try hostConfig(json)
        let error = #expect(throws: EngineError.self) { try Engine.refuseUnsupported(hc) }
        #expect(error?.description.contains(name) == true)
        #expect(["emove", "leave out", "use the default", "invalid"].contains { error?.description.contains($0) == true })
    }
}
