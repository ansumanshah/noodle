import Foundation
import Testing
@testable import NoodleEngine

@Suite struct VMStatusUsageTests {
    @Test func usageFromAnOlderGuestHasNoDiskFree() throws {
        let json = #"{"cpus":2,"memoryMiB":2048,"memoryUsed":5,"cpuBusy":1,"cpuTotal":2}"#
        let usage = try JSONDecoder().decode(VMStatus.Usage.self, from: Data(json.utf8))
        #expect(usage.diskFree == nil && usage.diskTotal == nil)
        #expect(usage.memoryUsed == 5)
    }

    @Test func usageCarriesDiskFreeWhenTheGuestReportsIt() throws {
        let json = #"{"cpus":2,"memoryMiB":2048,"diskFree":123456,"diskTotal":654321}"#
        let usage = try JSONDecoder().decode(VMStatus.Usage.self, from: Data(json.utf8))
        #expect(usage.diskFree == 123456 && usage.diskTotal == 654321)
    }
}
