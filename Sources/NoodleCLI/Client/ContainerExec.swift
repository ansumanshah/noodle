import Darwin
import Foundation

/// Where a command's standard input comes from.
enum ExecInput: Sendable {
    case none, data(Data), descriptor(Int32)
}

struct ExecResult: Equatable {
    /// Nil when the time limit passed first.
    let exitCode: Int?
}

extension ContainerEngine {
    /// Runs a command in a running container and streams its output: 1 is stdout, 2 is stderr.
    func exec(_ name: String, command: [String], env: [String] = [], input: ExecInput = .none, limit: TimeInterval? = nil,
              output: (UInt8, Data) throws -> Void) throws -> ExecResult {
        let container = try owned(name)
        let reply = try call("POST", "/containers/\(container.id)/exec", json: [
            "AttachStdin": input.attaches, "AttachStdout": true, "AttachStderr": true, "Cmd": command, "Env": env,
        ])
        guard let id = (try JSONSerialization.jsonObject(with: reply.body) as? [String: Any])?["Id"] as? String else {
            throw CLIError("unexpected exec reply from the Noodle engine")
        }
        guard try stream(id, input: input, deadline: limit.map { Date().addingTimeInterval($0) }, output: output) else {
            return ExecResult(exitCode: nil)
        }
        // The engine records the exit just after the output ends.
        for _ in 0..<500 {
            let state = try object("/exec/\(id)/json")
            if state["Running"] as? Bool == false, let code = state["ExitCode"] as? Int { return ExecResult(exitCode: code) }
            Thread.sleep(forTimeInterval: 0.01)
        }
        throw CLIError("lost the connection to the command; it may still be running in \(container.name)")
    }

    /// `POST /exec/{id}/start` turns the connection into a raw pipe. False when the deadline passed first.
    private func stream(_ id: String, input: ExecInput, deadline: Date?, output: (UInt8, Data) throws -> Void) throws -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CLIError("could not open a socket") }
        defer {
            // Wakes a writer blocked on a command that stopped reading.
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, [Int32(1)], socklen_t(MemoryLayout<Int32>.size))
        guard DockerHTTP.connect(fd, path: socketPath) == true else { throw CLIError.engineDown("cannot connect to \(socketPath)") }
        let body = #"{"Detach":false,"Tty":false}"#
        let request = "POST /exec/\(id)/start HTTP/1.1\r\nHost: docker\r\nContent-Type: application/json\r\n"
            + "Connection: Upgrade\r\nUpgrade: tcp\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body
        guard Self.writeAll(fd, Data(request.utf8)) else { throw CLIError("could not send the command to the Noodle engine") }

        var head = Data(), upgraded = false, decoder = MuxDecoder()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            if let deadline {
                var waiter = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let left = deadline.timeIntervalSinceNow
                if left <= 0 || poll(&waiter, 1, Int32(min(left, 3_600) * 1000) + 1) == 0 { return false }
            }
            let count = read(fd, &buffer, buffer.count)
            if count <= 0 { break }
            var data = Data(buffer[0..<count])
            if !upgraded {
                head.append(data)
                guard let end = head.range(of: Data("\r\n\r\n".utf8)) else { continue }
                let status = String(decoding: head.prefix(12), as: UTF8.self).split(separator: " ").last.flatMap { Int($0) } ?? 0
                guard status == 101 || status == 200 else { throw Self.failure(status, Data(head[end.upperBound...])) }
                upgraded = true
                data = Data(head[end.upperBound...])
                // Only now: bytes sent earlier would be read as a second request.
                Self.feed(input, into: fd)
            }
            try decoder.feed(data, output)
        }
        guard upgraded else { throw CLIError("the Noodle engine closed the connection before the command started") }
        return true
    }

    /// Writes the input on its own thread, a piece at a time, then half-closes so the command sees end of input.
    private static func feed(_ input: ExecInput, into socket: Int32) {
        guard input.attaches else { return }
        let fd = dup(socket)
        Thread.detachNewThread {
            defer { close(fd) }
            switch input {
            case .none: return
            case .data(let data): guard writeAll(fd, data) else { return }
            case .descriptor(let source):
                var buffer = [UInt8](repeating: 0, count: 1 << 18)
                while true {
                    let count = read(source, &buffer, buffer.count)
                    if count < 0 && errno == EINTR { continue }
                    if count <= 0 { break }
                    guard writeAll(fd, Data(buffer[0..<count])) else { return }
                }
            }
            shutdown(fd, SHUT_WR)
        }
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = write(fd, raw.baseAddress.map { $0 + offset }, raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { return false }
                offset += count
            }
            return true
        }
    }
}

extension ExecInput {
    var attaches: Bool { if case .none = self { false } else { true } }
}
