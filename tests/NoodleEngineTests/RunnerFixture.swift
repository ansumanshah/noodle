import Darwin
import Foundation
import Testing
@testable import NoodleCore
import NoodleModels

private final class ModelTestBundle: NSObject {}

struct RunnerFixture {
    static var canBindLoopback: Bool { (try? availablePort()) != nil }
    static func executableURL(testBundle: URL, override: String?) -> URL {
        if let override, !override.isEmpty { return URL(fileURLWithPath: override) }
        let products = testBundle.pathExtension == "xctest" ? testBundle.deletingLastPathComponent() : testBundle
        return products.appendingPathComponent("noodle")
    }

    let home: URL
    let port: Int
    private let executable: URL
    private let server: URL

    init(needsListener: Bool = true) throws {
        executable = Self.executableURL(testBundle: Bundle(for: ModelTestBundle.self).bundleURL,
            override: ProcessInfo.processInfo.environment["NOODLE_BIN"])
        try #require(FileManager.default.isExecutableFile(atPath: executable.path), "Build noodle alongside the active tests or set NOODLE_BIN")
        home = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-model-runner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        server = MLXServeRuntime.installation(in: home.appendingPathComponent("models")).appendingPathComponent("mlx-serve")
        do {
            try FileManager.default.createDirectory(at: server.deletingLastPathComponent().appendingPathComponent("lib"), withIntermediateDirectories: true)
            try Data().write(to: server.deletingLastPathComponent().appendingPathComponent("lib/libmlx.dylib"))
            try Data(Self.serverScript.utf8).write(to: server)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: server.path)
            let weights = home.appendingPathComponent("fixture.gguf")
            try (Data("GGUF".utf8) + Data(repeating: 0, count: 24)).write(to: weights)
            port = needsListener ? try Self.availablePort() : 11345
            let result = command(["import", weights.path, "fixture"])
            try #require(result.code == 0, Comment(rawValue: result.output))
        } catch {
            try? FileManager.default.removeItem(at: home)
            throw error
        }
    }

    func command(_ arguments: [String], environment: [String: String] = [:]) -> (code: Int32, output: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["model"] + arguments
        var values = ProcessInfo.processInfo.environment
        values.removeValue(forKey: "NOODLE_MODEL_KEEP_ALIVE")
        values["NOODLE_HOME"] = home.path
        values["NOODLE_LOCAL_NAMES"] = "0"
        // The budget asks the live daemon what containers hold; tests must not depend on it.
        values["NOODLE_MODEL_BUDGET"] = "off"
        values.merge(environment) { _, new in new }
        process.environment = values
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func serve(keepAlive: String, environment: [String: String] = [:]) throws {
        let result = command(["serve", "fixture", "--port", String(port), "--keep-alive", keepAlive],
                             environment: environment)
        try #require(result.code == 0, Comment(rawValue: result.output))
    }

    func eventually(seconds: Double = 30, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
    }

    /// One pid per runtime start, appended by the fake runtime.
    func startedPIDs() -> [Int32] {
        ((try? String(contentsOf: home.appendingPathComponent("starts"), encoding: .utf8)) ?? "")
            .split(separator: "\n").compactMap { Int32($0) }
    }

    func supervisorPID() throws -> Int32 {
        let data = try Data(contentsOf: home.appendingPathComponent("models/session.json"))
        let session = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require((session["process"] as? [String: Any])?["pid"] as? NSNumber).int32Value
    }

    func install(_ id: String, mlx: Bool = false) throws {
        let source = home.appendingPathComponent("input-" + id + (mlx ? ".mlx" : ".gguf"))
        if mlx {
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try Data(#"{"model_type":"qwen3"}"#.utf8).write(to: source.appendingPathComponent("config.json"))
            try Data("{}".utf8).write(to: source.appendingPathComponent("tokenizer.json"))
            try Data(repeating: 0, count: 24).write(to: source.appendingPathComponent("model.safetensors"))
        } else {
            try (Data("GGUF".utf8) + Data(repeating: 0, count: 24)).write(to: source)
        }
        let result = command(["import", source.path, id])
        try #require(result.code == 0, Comment(rawValue: result.output))
    }

    func status() throws -> LocalModelStatus {
        let result = command(["status", "--json"])
        try #require(result.code == 0, Comment(rawValue: result.output))
        return try JSONDecoder().decode(LocalModelStatus.self, from: Data(result.output.utf8))
    }

    func endpoint() throws -> LocalModelEndpoint {
        let result = command(["endpoint", "--json"])
        try #require(result.code == 0, Comment(rawValue: result.output))
        return try JSONDecoder().decode(LocalModelEndpoint.self, from: Data(result.output.utf8))
    }

    func request(endpoint: LocalModelEndpoint, path: String, body: [String: Any]? = nil) throws -> URLRequest {
        let root = endpoint.baseURL.deletingLastPathComponent()
        var request = URLRequest(url: root.appendingPathComponent(path))
        request.timeoutInterval = 60
        request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    func recordActiveSession(pid: Int32, keepAlive: LocalModelKeepAlive?) throws {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        try #require(proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size)
        _ = try saveSession(keepAlive: keepAlive, process: ["pid": pid, "seconds": info.pbi_start_tvsec,
                                                          "microseconds": info.pbi_start_tvusec])
        try Data("fixture-policy-key\n".utf8).write(to: home.appendingPathComponent("models/key"))
        try Data("Authorization: Bearer fixture-policy-key\n".utf8).write(to: home.appendingPathComponent("models/auth.header"))
    }

    /// The fake runtime records its arguments and parent pid, then idles like a server. `_exec` stays alive
    /// as its supervisor, so the test stops it with SIGTERM once the file appears.
    func captureLaunch(keepAlive: LocalModelKeepAlive) throws -> ([String], Int32, Int32) {
        let capture = home.appendingPathComponent("captured.json")
        try Data("#!/usr/bin/python3\nimport json, os, sys, time\nopen(sys.argv[0] + '.tmp', 'w').write(json.dumps({'arguments':sys.argv[1:],'pid':os.getppid()}))\nos.rename(sys.argv[0] + '.tmp', '\(capture.path)')\ntime.sleep(60)\n".utf8).write(to: server)
        let id = try saveSession(keepAlive: keepAlive)
        let sessionFile = home.appendingPathComponent("models/session.json")
        let launcher = Process()
        launcher.executableURL = executable
        launcher.arguments = ["model", "_exec", id]
        var values = ProcessInfo.processInfo.environment
        values["NOODLE_HOME"] = home.path
        values["NOODLE_LOCAL_NAMES"] = "0"
        values["NOODLE_MODEL_BUDGET"] = "off"
        launcher.environment = values
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        launcher.standardInput = FileHandle.nullDevice
        try launcher.run()
        defer {
            launcher.terminate()
            launcher.waitUntilExit()
        }
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: capture.path) { Thread.sleep(forTimeInterval: 0.05) }
        let result = (output: String(decoding: (try? Data(contentsOf: capture)) ?? Data(), as: UTF8.self), code: Int32(0))
        struct Captured: Decodable { let arguments: [String]; let pid: Int32 }
        let captured = try JSONDecoder().decode(Captured.self, from: Data(result.output.utf8))
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: sessionFile)) as? [String: Any])
        let process = try #require(saved["process"] as? [String: Any])
        let pid = try #require(process["pid"] as? NSNumber).int32Value
        return (captured.arguments, captured.pid, pid)
    }

    private func saveSession(keepAlive: LocalModelKeepAlive?, process: [String: Any]? = nil) throws -> String {
        let id = UUID().uuidString
        var session: [String: Any] = ["id": id, "model": "fixture", "host": "127.0.0.1", "port": port,
                                     "executable": server.path, "backend": "llama.cpp"]
        if let keepAlive { session["keepAlive"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(keepAlive)) }
        if let process { session["process"] = process }
        let key = String(repeating: "a", count: 64)
        try Data((key + "\n").utf8).write(to: home.appendingPathComponent("models/key"))
        try Data(("Authorization: Bearer " + key + "\n").utf8).write(to: home.appendingPathComponent("models/auth.header"))
        try JSONSerialization.data(withJSONObject: session).write(to: home.appendingPathComponent("models/session.json"))
        return id
    }

    func cleanUp() {
        for _ in 0..<4 { _ = command(["stop"]) }
        try? FileManager.default.removeItem(at: home)
    }

    private static func availablePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
            }
        }
        guard result else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}
