import Foundation
import Testing
@testable import NoodleCLI

@Suite struct ModelTailscaleTests {
    /// Answers like Tailscale 1.106 and records what changed its settings.
    private final class Fake {
        var status = #"{"BackendState":"Running","Self":{"DNSName":"mac.tail1.ts.net."},"CertDomains":["mac.tail1.ts.net"]}"#
        var serve = "{}"
        var changes: [String] = []
        func run(_ args: [String]) -> (code: Int32, out: String) {
            switch args {
            case ["status", "--json"]: return (0, status)
            case ["serve", "status", "--json"]: return (0, serve)
            default:
                changes.append(args.joined(separator: " "))
                serve = args.last == "off" ? "{}" : Self.serving(args.last ?? "")
                return (0, "")
            }
        }
        static func serving(_ target: String) -> String {
            #"{"TCP":{"11347":{"HTTPS":true}},"Web":{"mac.tail1.ts.net:11347":{"Handlers":{"/":{"Proxy":"\#(target)"}}}}}"#
        }
    }

    private func home() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tailscale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("models"), withIntermediateDirectories: true)
        return root
    }

    @Test func sharesOnTheTailnetThenRemovesOnlyThat() throws {
        let root = try home(), fake = Fake()
        defer { try? FileManager.default.removeItem(at: root) }
        let tailscale = ModelTailscale(root: root, run: fake.run)
        try tailscale.turnOff()
        #expect(fake.changes.isEmpty && !tailscale.wanted)
        try tailscale.publish(httpsPort: 11346)
        #expect(tailscale.baseURL(httpsPort: 11346) == "https://mac.tail1.ts.net:11347/v1" && tailscale.baseURL(httpsPort: 12001) == nil)
        // Another model port later: the entry is ours, so it is replaced.
        try tailscale.publish(httpsPort: 12001)
        // The model stopped: nothing may point at the freed port, and the next start publishes again.
        try tailscale.unpublish()
        #expect(tailscale.wanted && tailscale.baseURL(httpsPort: 12001) == nil)
        try tailscale.publish(httpsPort: 12001)
        try tailscale.turnOff()
        #expect(!tailscale.wanted)
        #expect(fake.changes == ["serve --bg --yes --https=11347 https+insecure://127.0.0.1:11346",
                                 "serve --bg --yes --https=11347 https+insecure://127.0.0.1:12001",
                                 "serve --yes --https=11347 off",
                                 "serve --bg --yes --https=11347 https+insecure://127.0.0.1:12001",
                                 "serve --yes --https=11347 off"])
    }

    @Test func leavesAnEntryTheUserPutInItsPlace() throws {
        let root = try home(), fake = Fake()
        defer { try? FileManager.default.removeItem(at: root) }
        let tailscale = ModelTailscale(root: root, run: fake.run)
        try tailscale.publish(httpsPort: 11346)
        fake.serve = Fake.serving("http://127.0.0.1:3000")
        #expect(throws: CLIError.self) { try tailscale.publish(httpsPort: 11346) }
        try tailscale.turnOff()
        #expect(fake.changes.count == 1 && !tailscale.wanted)
    }

    @Test func keepsTheRecordWhenTheEntryMayStillBeThere() throws {
        let root = try home(), fake = Fake()
        defer { try? FileManager.default.removeItem(at: root) }
        try ModelTailscale(root: root, run: fake.run).publish(httpsPort: 11346)
        let gone = ModelTailscale(root: root, run: nil)
        let error = #expect(throws: CLIError.self) { try gone.turnOff() }
        #expect(error?.description.contains("tailscale serve --https=11347 off") == true && gone.wanted)
        fake.serve = "warning: not JSON"
        #expect(throws: CLIError.self) { try ModelTailscale(root: root, run: fake.run).turnOff() }
        #expect(gone.baseURL(httpsPort: 11346) != nil)
    }

    @Test(arguments: [
        (#"{"BackendState":"Stopped","Self":{"DNSName":"mac.tail1.ts.net."}}"#, "{}", "not connected"),
        (#"{"BackendState":"Running","Self":{"DNSName":"mac.tail1.ts.net."},"CertDomains":null}"#, "{}", "certificates are off"),
        (nil, Fake.serving("http://127.0.0.1:3000"), "something else"),
    ])
    func saysWhyAndChangesNothing(status: String?, serve: String, message: String) throws {
        let root = try home(), fake = Fake()
        defer { try? FileManager.default.removeItem(at: root) }
        if let status { fake.status = status }
        fake.serve = serve
        let tailscale = ModelTailscale(root: root, run: fake.run)
        let error = #expect(throws: CLIError.self) { try tailscale.publish(httpsPort: 11346) }
        #expect(error?.description.contains(message) == true && fake.changes.isEmpty && !tailscale.wanted)
    }

    @Test func missingTailscaleSaysWhereToGetIt() throws {
        let error = #expect(throws: CLIError.self) { try ModelTailscale(root: home(), run: nil).publish(httpsPort: 11346) }
        #expect(error?.description.contains("not installed") == true)
    }
}
