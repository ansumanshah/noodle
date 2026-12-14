import Darwin
import Foundation

// noodle-computer: runs inside a macOS machine as a LaunchAgent of the logged-in user (ADR 0035). It listens on
// vsock only, never on the guest network, and serves only the host (CID 2). One JSON object per line each way:
//   {"op":"tree"} -> {"ok":true,"text":"..."}     {"op":"screenshot"} -> {"ok":true,"png":"<base64>","text":"..."}
//   {"op":"click","ref":12} {"op":"type","text":"hi"} {"op":"key","key":"cmd+n"} {"op":"scroll","x":1,"y":2,"dy":5}

signal(SIGPIPE, SIG_IGN)
let port = CommandLine.arguments.dropFirst().first.flatMap(UInt32.init) ?? ComputerText.port
let desktop = Desktop()
let serial = NSLock()

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("noodle-computer: \(message)\n".utf8))
    exit(1)
}

/// The reply line for one request line. Every failure is a reply, never a dropped connection.
func reply(to line: Data) -> Data {
    var object: [String: Any]
    do {
        let request = try ComputerText.Request(line: line)
        serial.lock()
        defer { serial.unlock() }
        object = try desktop.handle(request)
        object["ok"] = true
    } catch {
        object = ["ok": false, "error": "\(error)"]
    }
    return ((try? JSONSerialization.data(withJSONObject: object)) ?? Data(#"{"ok":false,"error":"encoding"}"#.utf8)) + Data("\n".utf8)
}

func serve(_ client: Int32) {
    defer { close(client) }
    var pending = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
        let count = read(client, &buffer, buffer.count)
        guard count > 0 else { return }
        pending.append(contentsOf: buffer[0..<count])
        while let end = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<end]
            pending = Data(pending[(end + 1)...])
            let answer = reply(to: Data(line))
            guard answer.withUnsafeBytes({ writeAll(client, $0) }) else { return }
        }
        if pending.count > ComputerText.maximumRequestBytes { return }
    }
}

func writeAll(_ fd: Int32, _ bytes: UnsafeRawBufferPointer) -> Bool {
    var offset = 0
    while offset < bytes.count {
        let written = write(fd, bytes.baseAddress! + offset, bytes.count - offset) // swiftlint:disable:this force_unwrapping
        if written <= 0 { return false }
        offset += written
    }
    return true
}

let listener = socket(AF_VSOCK, SOCK_STREAM, 0)
guard listener >= 0 else { fail("this machine has no vsock device (errno \(errno))") }
var address = sockaddr_vm()
address.svm_len = UInt8(MemoryLayout<sockaddr_vm>.size)
address.svm_family = sa_family_t(AF_VSOCK)
address.svm_port = port
address.svm_cid = VMADDR_CID_ANY
let bound = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_vm>.size)) }
}
guard bound == 0, listen(listener, 8) == 0 else { fail("cannot listen on vsock port \(port) (errno \(errno))") }

while true {
    var peer = sockaddr_vm()
    var length = socklen_t(MemoryLayout<sockaddr_vm>.size)
    let client = withUnsafeMutablePointer(to: &peer) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listener, $0, &length) }
    }
    if client < 0 {
        if errno != EINTR { usleep(100_000) }
        continue
    }
    // Only the host. Another guest cannot reach this socket, but refuse anything that is not CID 2 anyway.
    guard peer.svm_cid == VMADDR_CID_HOST else { close(client); continue }
    Thread.detachNewThread { serve(client) }
}
