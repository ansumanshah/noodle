import Foundation
import NoodleCore
import Testing
@testable import NoodleEngine

@Suite struct LocalVolumeMountTests {
    @Test func bindAndMemoryOptionsAreUnderstood() throws {
        #expect(try LocalVolumeMount.parse([:]) == nil)
        #expect(try LocalVolumeMount.parse(["type": "none", "o": "bind", "device": "/a"]) == .folder(path: "/a", readOnly: false))
        #expect(try LocalVolumeMount.parse(["type": "none", "o": "rbind,ro", "device": "/a"]) == .folder(path: "/a", readOnly: true))
        #expect(try LocalVolumeMount.parse(["type": "tmpfs", "o": "size=100m,uid=1000", "device": "tmpfs"]) == .memory(options: "size=104857600,uid=1000"))
    }

    @Test(arguments: [
        ["type": "nfs", "o": "addr=10.0.0.1,rw", "device": ":/export"], ["type": "none", "o": "bind", "device": "./data"],
        ["type": "none", "o": "bind,uid=5", "device": "/a"], ["type": "btrfs", "device": "/dev/x"], ["device": "/a", "o": "bind"],
        ["type": "none", "o": "bind"], ["foo": "bar"], ["size": "10g"], ["type": "tmpfs", "device": "tmpfs", "o": "size=x"],
    ]) func optionsThatCannotBeAppliedAreRefused(_ options: [String: String]) {
        #expect(throws: EngineError.self) { try LocalVolumeMount.parse(options) }
    }

    @Test func tmpfsOptionsAreCheckedBeforeTheyReachLinux() throws {
        #expect(try TmpfsOptions.normalize(["rprivate", "exec", "size=64k", "mode=1770"]) == "exec,size=65536,mode=1770")
        #expect(try TmpfsOptions.normalize(["size=50%"]) == "size=50%")
        for bad in ["mode=9", "size=0%", "huge=always", "uid=", "wat"] { #expect(throws: EngineError.self) { try TmpfsOptions.normalize([bad]) } }
    }
}
