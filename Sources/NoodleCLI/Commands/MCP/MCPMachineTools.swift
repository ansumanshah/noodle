import Darwin
import Foundation
import NoodleModels

/// `machine_*` MCP tools (ADR 0035): drive the desktop inside a machine through its guest helper, never the Mac's own screen.
/// Each machine that offers this serves a unix socket that its host process bridges to vsock port 1040 in the guest.
struct MCPMachineTools: Sendable {
    let home: URL
    /// Click, type, key and scroll. Off unless the server was started with `noodle mcp --machines`; tree and screenshot only read.
    var input = false

    static let names = ["machine_tree", "machine_screenshot", "machine_click", "machine_type", "machine_key", "machine_scroll"]
    static let readNames = ["machine_tree", "machine_screenshot"]

    /// The tools this server offers: the read pair always, the input four only when `input` is on.
    var tools: [[String: Any]] { Self.tools.filter { input || Self.readNames.contains($0["name"] as? String ?? "") } }
    /// A screenshot is the biggest answer: a 1440x900 PNG is about 1 MB of base64.
    static let maximumReplyBytes = 32 << 20

    // MARK: - Schemas

    static var tools: [[String: Any]] {
        let machine: [String: Any] = ["type": "string", "description": "Machine name. Optional when only one machine offers its desktop."]
        let ref: [String: Any] = ["type": "integer", "description": "Element number from machine_tree."]
        let x: [String: Any] = ["type": "number", "description": "Screen x in points (the screenshot's pixels)."]
        let y: [String: Any] = ["type": "number", "description": "Screen y in points."]
        func tool(_ name: String, _ description: String, readOnly: Bool, _ properties: [String: Any], required: [String] = []) -> [String: Any] {
            ["name": name, "description": description,
             "annotations": ["readOnlyHint": readOnly, "destructiveHint": !readOnly, "openWorldHint": false],
             "inputSchema": ["type": "object", "required": required, "properties": properties.merging(["machine": machine]) { a, _ in a }]]
        }
        return [
            tool("machine_tree", "Accessibility tree of an app inside a machine, one line per element: [ref] role \"title\" x,y wxh. "
                 + "Use this first; it is faster and cheaper than a screenshot. Refs last until the next tree.", readOnly: true,
                 ["app": ["type": "string", "description": "App name or bundle id (Finder, Dock, TextEdit). Default: the frontmost app."],
                  "limit": ["type": "integer", "description": "Most elements to list (default 400)."]]),
            tool("machine_screenshot", "Screenshot of the machine's display as PNG. Its pixels are the click coordinates.", readOnly: true, [:]),
            tool("machine_click", "Click an element by ref (pressed through accessibility when it can be) or a point.", readOnly: false,
                 ["ref": ref, "x": x, "y": y, "button": ["type": "string", "enum": ["left", "right"]],
                  "count": ["type": "integer", "description": "2 for a double click."]]),
            tool("machine_type", "Type text into the focused field inside the machine. Newlines press Return.", readOnly: false,
                 ["text": ["type": "string"]], required: ["text"]),
            tool("machine_key", "Press a key or shortcut inside the machine: return, escape, tab, left, f5, cmd+n, cmd+shift+t.", readOnly: false,
                 ["key": ["type": "string"], "repeat": ["type": "integer"]], required: ["key"]),
            tool("machine_scroll", "Scroll at an element or point. Positive dy scrolls down, positive dx right, in lines.", readOnly: false,
                 ["ref": ref, "x": x, "y": y, "dx": ["type": "integer"], "dy": ["type": "integer"]]),
        ]
    }

    // MARK: - Calls

    func call(_ name: String, _ arguments: [String: Any]) throws -> [[String: Any]] {
        guard input || Self.readNames.contains(name) else {
            throw ModelToolError("Input to machines is off. The user can turn it on by starting the server as `noodle mcp --machines`.")
        }
        var request = arguments.filter { $0.key != "machine" }
        request["op"] = String(name.dropFirst("machine_".count))
        let answer = try send(request, to: try socket(for: arguments["machine"] as? String))
        guard answer["ok"] as? Bool == true else { throw ModelToolError(answer["error"] as? String ?? "The machine's helper failed.") }
        var content: [[String: Any]] = []
        if let png = answer["png"] as? String { content.append(["type": "image", "data": png, "mimeType": "image/png"]) }
        if let text = answer["text"] as? String { content.append(["type": "text", "text": MCPServer.cut(text)]) }
        return content
    }

    /// `computer/<name>.sock` for macOS machines run by `noodle-runner-vm mac-run`, `machines/<name>/computer` for Linux machines.
    func socket(for name: String?) throws -> String {
        let offered = available()
        if let name {
            guard !name.contains("/"), name != "..", let path = offered[name] else {
                throw ModelToolError("No running machine called \(name) offers its desktop." + Self.listing(offered))
            }
            return path
        }
        guard offered.count == 1, let only = offered.first else {
            throw ModelToolError(offered.isEmpty ? "No running machine offers its desktop. Start one with `noodle-runner-vm mac-run` (ADR 0035)."
                : "Name the machine." + Self.listing(offered))
        }
        return only.value
    }

    func available() -> [String: String] {
        var found: [String: String] = [:]
        let fm = FileManager.default
        let mac = home.appendingPathComponent("computer")
        for file in (try? fm.contentsOfDirectory(atPath: mac.path)) ?? [] where file.hasSuffix(".sock") {
            found[String(file.dropLast(5))] = mac.appendingPathComponent(file).path
        }
        let linux = home.appendingPathComponent("machines")
        for name in (try? fm.contentsOfDirectory(atPath: linux.path)) ?? [] {
            let path = linux.appendingPathComponent(name).appendingPathComponent("computer").path
            if fm.fileExists(atPath: path), found[name] == nil { found[name] = path }
        }
        return found
    }

    private static func listing(_ offered: [String: String]) -> String {
        offered.isEmpty ? "" : " Machines with a desktop: \(offered.keys.sorted().joined(separator: ", "))."
    }

    // MARK: - Wire

    // shortcut: a connection per call (well under 1 ms on a local socket); keep one open per machine if refs must survive reconnects.
    func send(_ request: [String: Any], to path: String) throws -> [String: Any] {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ModelToolError("Couldn't open a socket.") }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw ModelToolError("The machine's socket path is too long.") }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
        }
        var limit = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, [Int32(1)], socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw ModelToolError("The machine is not running, or its helper is not listening.") }
        let line = try JSONSerialization.data(withJSONObject: request) + Data("\n".utf8)
        let sent = line.withUnsafeBytes { raw in write(fd, raw.baseAddress, raw.count) }
        guard sent == line.count else { throw ModelToolError("Couldn't reach the machine's helper.") }
        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while !reply.contains(0x0A) {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else {
                throw ModelToolError(count < 0 && errno == EAGAIN ? "The machine's helper took longer than 15 s."
                    : "The machine's helper closed the connection. Is noodle-computer installed and logged in?")
            }
            reply.append(contentsOf: buffer[0..<count])
            guard reply.count <= Self.maximumReplyBytes else { throw ModelToolError("The machine's answer is over 32 MB.") }
        }
        let end = reply.firstIndex(of: 0x0A) ?? reply.endIndex
        guard let object = try? JSONSerialization.jsonObject(with: reply[..<end]) as? [String: Any] else {
            throw ModelToolError("The machine's helper sent something that is not JSON.")
        }
        return object
    }
}
