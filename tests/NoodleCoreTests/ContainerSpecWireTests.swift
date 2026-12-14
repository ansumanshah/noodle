import Foundation
import Testing
@testable import NoodleCore

@Suite struct ContainerSpecWireTests {
    @Test func defaultSpecMatchesTheEncoder() throws {
        let spec = ContainerSpec()
        #expect(try sorted(spec.wireValue()) == sorted(JSONValue(encoding: spec)))
    }

    @Test func everyFieldMatchesTheEncoder() throws {
        // Decoding reads every key, so a spec decoded from distinct values covers every field.
        let text = """
        {"layers":["a"],"argv":["b"],"env":["C=1"],"cwd":"/d","user":"1:2","tty":true,"stdin":true,"hostname":"h",
         "domainname":"dn","read_only":true,"privileged":true,"cap_add":["X"],"cap_drop":["Y"],"seccomp":"unconfined",
         "no_new_privs":true,"init":true,"ulimits":[{"name":"nofile","soft":1,"hard":2}],"sysctls":{"k":"v"},
         "memory":3,"cpus":1.5,"cpu_shares":4,"cpu_quota":5,"cpu_period":6,"memory_swap":7,"memory_reservation":8,
         "cpuset_cpus":"0","cpuset_mems":"0","pids_limit":9,"shm_size":10,"network_mode":"none","dns":["1.1.1.1"],
         "dns_search":["s"],"dns_options":["o"],"hosts":["127.0.0.1 x"],
         "mounts":[{"kind":"bind","source":"/a","target":"/b","read_only":true,"tmpfs_size":1}],
         "network":{"name":"n","ip":"10.0.0.2","gateway":"10.0.0.1","prefix":24,"mac":"m"},"resolver":{"servers":["s"],"links":[]},
         "egress":[{"ip":"10.0.0.3","prefix":32,"port":443}]}
        """
        let spec = try JSONDecoder().decode(ContainerSpec.self, from: Data(text.utf8))
        let wire = try spec.wireValue()
        #expect(try sorted(wire) == sorted(JSONValue(encoding: spec)))
        // A field added to the struct must be added to wireValue too.
        #expect(wire.object?.count == Mirror(reflecting: spec).children.count)
    }
}

/// Sorted text, so 1.0 and 1 or key order do not count as a difference.
private func sorted(_ value: JSONValue) throws -> String {
    let any = try JSONSerialization.jsonObject(with: value.jsonData(), options: .fragmentsAllowed)
    let data = try JSONSerialization.data(withJSONObject: any, options: [.sortedKeys, .fragmentsAllowed])
    return String(decoding: data, as: UTF8.self)
}

@Test func egressLabelParsesAddressesPrefixesAndPorts() {
    #expect(GuestEgressRule.parse(label: "") == [])
    #expect(GuestEgressRule.parse(label: "10.1.2.3:443, 10.0.0.0/8") == [GuestEgressRule(ip: "10.1.2.3", port: 443), GuestEgressRule(ip: "10.0.0.0", prefix: 8)])
    for bad in ["example.com:443", "10.1.2.3:0", "10.1.2.3/33", "10.1.2.256", "::1", "10.1.2.3:443:1", "1.2.3"] {
        #expect(GuestEgressRule.parse(label: bad) == nil, "\(bad)")
    }
    #expect(GuestEgressRule.parse(label: Array(repeating: "1.1.1.1", count: 33).joined(separator: ",")) == nil)
}
