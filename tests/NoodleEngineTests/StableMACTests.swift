import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleVM

@Suite struct StableMACTests {
    @Test func sameDiskKeepsItsAddressAcrossBoots() {
        let paths = NoodlePaths(root: URL(fileURLWithPath: "/tmp/noodle-mac-test"))
        let settings = VMSettings(cpus: 2, memoryMiB: 2048)
        let a = VMBootConfiguration(paths: paths, settings: settings), b = VMBootConfiguration(paths: paths, settings: settings)
        let workload = VMBootConfiguration(paths: paths, settings: settings, role: .workload)
        #expect(a.macAddress == b.macAddress)
        #expect(a.macAddress != workload.macAddress)
        #expect(a.macAddress.hasPrefix("02:"))
        #expect(a.macAddress.split(separator: ":").count == 6)
    }
}
