import Foundation
import Testing
@testable import NoodleEngine
@testable import NoodleCore

func tempPaths() -> NoodlePaths {
    NoodlePaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("noodle-eng-" + UUID().uuidString, isDirectory: true))
}

/// Registers a tiny local image (one tar layer) so containers can be created without a registry or VM.
func makeImage(_ engine: Engine, tag: String = "tiny:latest", cmd: [String]? = ["sh"], entrypoint: [String]? = nil,
               env: [String] = ["PATH=/bin", "A=1"], volumes: [String]? = nil) async throws -> LocalImage {
    let store = engine.imageStore
    let tarURL = store.blobs.tempURL()
    let w = try TarWriter(url: tarURL)
    try w.addFile("hello.txt", data: Data("hi".utf8))
    try w.finish()
    let digest = try Digest.sha256(file: tarURL)
    let size = try #require(FileManager.default.attributesOfItem(atPath: tarURL.path)[.size] as? NSNumber).int64Value
    try store.blobs.install(tarURL, as: digest)
    var cfg = ImageConfig()
    cfg.architecture = "arm64"; cfg.os = "linux"; cfg.created = ISO8601.string(Date())
    var rc = ImageConfig.RuntimeConfig()
    rc.cmd = cmd; rc.entrypoint = entrypoint; rc.env = env; rc.workingDir = "/work"
    if let volumes { rc.volumes = Dictionary(uniqueKeysWithValues: volumes.map { ($0, ImageConfig.EmptyObject()) }) }
    rc.exposedPorts = ["80/tcp": ImageConfig.EmptyObject()]
    cfg.config = rc
    return try await store.register(config: cfg, layers: [LayerRef(digest: digest, diffID: digest, mediaType: MediaType.ociLayerTar, size: size)], tags: [tag])
}

@Suite struct EngineModelTests {
    @Test func filtersParseBothForms() {
        let f = Filters.parse(#"{"status":["running","exited"],"label":["a=b","c"]}"#)
        #expect(f["status"] == ["running", "exited"])
        #expect(f.matchLabels(["a": "b", "c": "x"]))
        #expect(!f.matchLabels(["a": "b"]))
        let legacy = Filters.parse(#"{"dangling":{"true":true}}"#)
        #expect(legacy.bool("dangling") == true)
        #expect(Filters.parse(nil).values.isEmpty)
        #expect(Filters.parse("garbage").values.isEmpty)
        let neg = Filters.parse(#"{"label!":["x=1"]}"#)
        #expect(!neg.matchLabels(["x": "1"]))
        #expect(neg.matchLabels(["x": "2"]))
    }

    @Test func createRequestMatchesDockerBody() throws {
        let body = #"""
        {"Image":"alpine","Cmd":"echo hi","Env":["A=1"],"Tty":true,"ExposedPorts":{"80/tcp":{}},
         "HostConfig":{"Binds":["/Users/me/x:/x:ro"],"PortBindings":{"80/tcp":[{"HostIp":"","HostPort":"8080"}]},
                       "RestartPolicy":{"Name":"on-failure","MaximumRetryCount":3},"Memory":268435456,"NanoCpus":1500000000},
         "NetworkingConfig":{"EndpointsConfig":{"mynet":{"Aliases":["web"]}}}}
        """#
        let req = try JSONDecoder().decode(ContainerCreateRequest.self, from: Data(body.utf8))
        #expect(req.config.Image == "alpine")
        #expect(req.config.Cmd == ["echo hi"])          // string form becomes a single argv
        #expect(req.config.Tty)
        #expect(req.hostConfig.Binds == ["/Users/me/x:/x:ro"])
        #expect(req.hostConfig.PortBindings?["80/tcp"]??.first?.HostPort == "8080")
        #expect(req.hostConfig.RestartPolicy.Name == "on-failure")
        #expect(req.hostConfig.RestartPolicy.MaximumRetryCount == 3)
        #expect(req.hostConfig.Memory == 268435456)
        #expect(req.networking.EndpointsConfig?["mynet"]?.Aliases == ["web"])
        // null and missing fields are tolerated
        let sparse = try JSONDecoder().decode(ContainerCreateRequest.self, from: Data(#"{"Image":"x","Cmd":null,"HostConfig":null}"#.utf8))
        #expect(sparse.config.Cmd == nil)
        #expect(sparse.hostConfig.NetworkMode == "default")
        // encodes the Config fields at top level next to HostConfig
        let out = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as? [String: Any])
        #expect(out["Image"] as? String == "alpine")
        #expect(out["HostConfig"] != nil)
    }

    @Test func ipamAllocatesAndReleases() throws {
        let net = try #require(IPv4Net(cidr: "172.18.0.0/16"))
        #expect(IPv4Net.string(net.gateway) == "172.18.0.1")
        var ipam = IPAM(net: net, gateway: nil)
        let a = try ipam.allocate(for: "a"), b = try ipam.allocate(for: "b")
        #expect(IPv4Net.string(a) == "172.18.0.2")
        #expect(IPv4Net.string(b) == "172.18.0.3")
        #expect(try ipam.allocate(for: "a") == a)                  // idempotent per container
        ipam.release(container: "a")
        let want = try #require(IPv4Net.parse("172.18.5.5"))
        #expect(try ipam.allocate(for: "c", preferred: want) == want)
        #expect(throws: EngineError.self) { try ipam.allocate(for: "d", preferred: want) }
        #expect(throws: EngineError.self) { try ipam.allocate(for: "d", preferred: net.gateway) }
        let fixed = try #require(IPv4Net.parse("10.0.0.5"))
        #expect(throws: EngineError.self) { try ipam.allocate(for: "d", preferred: fixed) }
        #expect(MAC.forIP(a) == "02:42:ac:12:00:02")
        let wide = try #require(IPv4Net(cidr: "10.0.0.0/8"))
        let narrow = try #require(IPv4Net(cidr: "10.1.0.0/16"))
        #expect(wide.overlaps(narrow))
        #expect(IPv4Net(cidr: "garbage") == nil)
    }

    @Test func ipamStaysInsideItsRange() throws {
        let net = try #require(IPv4Net(cidr: "10.9.0.0/24"))
        let range = try #require(IPv4Net(cidr: "10.9.0.8/30"))
        var ipam = IPAM(net: net, gateway: nil, range: range, reserved: [], label: "10.9.0.0/24")
        #expect(IPv4Net.string(try ipam.allocate(for: "a")) == "10.9.0.8")
        #expect(IPv4Net.string(try ipam.allocate(for: "b")) == "10.9.0.9")
        #expect(IPv4Net.string(try ipam.allocate(for: "c")) == "10.9.0.10")
        #expect(IPv4Net.string(try ipam.allocate(for: "d")) == "10.9.0.11")
        #expect(throws: EngineError.self) { try ipam.allocate(for: "e") }
        // A static address may sit outside the range as long as it is in the subnet.
        let outside = try #require(IPv4Net.parse("10.9.0.100"))
        #expect(try ipam.allocate(for: "f", preferred: outside) == outside)
    }

    @Test func ipamSkipsReservedAddresses() throws {
        let net = try #require(IPv4Net(cidr: "10.9.0.0/29"))
        let reserved = try #require(IPv4Net.parse("10.9.0.2"))
        var ipam = IPAM(net: net, gateway: nil, range: nil, reserved: [reserved], label: "10.9.0.0/29")
        #expect(IPv4Net.string(try ipam.allocate(for: "a")) == "10.9.0.3")
        #expect(throws: EngineError.self) { try ipam.allocate(for: "b", preferred: reserved) }
    }

    @Test func signalNames() throws {
        #expect(try Engine.signalNumber("SIGKILL") == 9)
        #expect(try Engine.signalNumber("term") == 15)
        #expect(try Engine.signalNumber("2") == 2)
        #expect(try Engine.signalNumber(nil) == 15)
        #expect(throws: EngineError.self) { try Engine.signalNumber("NOPE") }
    }

    @Test func envMergeAndChanges() {
        #expect(Engine.mergeEnv(["A=1", "B=2"], ["B=3", "C=4"]) == ["A=1", "B=3", "C=4"])
        var cfg = ContainerConfig()
        Engine.applyChanges(["CMD [\"nginx\",\"-g\",\"daemon off;\"]", "ENV FOO=bar BAZ=1", "EXPOSE 8080", "WORKDIR /srv", "LABEL a=b", "USER app", "ENTRYPOINT /run.sh"], to: &cfg)
        #expect(cfg.Cmd == ["nginx", "-g", "daemon off;"])
        #expect(cfg.Env == ["FOO=bar", "BAZ=1"])
        #expect(cfg.ExposedPorts?["8080/tcp"] != nil)
        #expect(cfg.WorkingDir == "/srv")
        #expect(cfg.Labels?["a"] == "b")
        #expect(cfg.User == "app")
        #expect(cfg.Entrypoint == ["/bin/sh", "-c", "/run.sh"])
    }

    @Test func humanDurations() {
        #expect(Engine.humanDuration(0.2) == "Less than a second")
        #expect(Engine.humanDuration(30) == "30 seconds")
        #expect(Engine.humanDuration(75) == "About a minute")
        #expect(Engine.humanDuration(3 * 3600) == "3 hours")
        #expect(Engine.humanDuration(3 * 86400) == "3 days")
    }

    @Test func tarStatParsing() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("t-" + UUID().uuidString + ".tar")
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try TarWriter(url: url)
        try w.addFile("dir/hello.txt", data: Data("hello".utf8), mode: 0o640, mtime: 1_700_000_000)
        try w.finish()
        let head = try Data(contentsOf: url).prefix(512)
        let st = try #require(Engine.pathStat(fromTarHeader: Data(head)))
        #expect(st.name == "hello.txt")
        #expect(st.size == 5)
        #expect(st.mode == 0o640)
    }
}
