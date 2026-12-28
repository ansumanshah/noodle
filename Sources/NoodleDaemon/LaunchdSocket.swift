import Darwin
import Foundation
import NoodleCore

@_silgen_name("launch_activate_socket")
private func launchActivateSocket(_ name: UnsafePointer<CChar>, _ fds: UnsafeMutablePointer<UnsafeMutablePointer<Int32>?>,
                                  _ count: UnsafeMutablePointer<Int>) -> Int32

/// The Docker socket launchd held while the engine was not running, with the connections that started the engine waiting in it.
enum LaunchdSocket {
    /// Nil when launchd did not start this process, or its agent holds no socket.
    static func take() -> Int32? {
        var fds: UnsafeMutablePointer<Int32>?, count = 0
        guard launchActivateSocket(SleepingEngine.socketName, &fds, &count) == 0, let fds else { return nil }
        defer { free(fds) }
        let all = (0..<count).map { fds[$0] }
        for fd in all { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }  // a child that kept it would hold clients of a stopped engine
        guard let fd = all.first else { return nil }
        all.dropFirst().forEach { close($0) }
        return fd
    }

    /// launchd also runs the engine once when it sets the socket up, at login. With no client waiting there is nothing to do yet.
    static func hasClient(_ fd: Int32) -> Bool {
        var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&ready, 1, 0) > 0
    }

    /// Whether clients of `socket` reach launchd's socket. Not after an engine that made its own took the link's place.
    static func isReached(from socket: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: socket.path)) != nil && FileManager.default.fileExists(atPath: socket.path)
    }

    /// Tells waiting clients why the engine cannot start. Without an answer they would hang while launchd starts it over and over.
    static func refuse(_ fd: Int32, _ message: String) {
        let body = (try? JSONEncoder().encode(["message": message])) ?? Data()
        let reply = Data("HTTP/1.1 500 Internal Server Error\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
        signal(SIGPIPE, SIG_IGN)
        let end = Date().addingTimeInterval(5)
        var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while Date() < end, poll(&ready, 1, 1000) > 0 {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            var wait = timeval(tv_sec: 0, tv_usec: 200_000)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
            var request = [UInt8](repeating: 0, count: 4096)
            _ = read(client, &request, request.count)
            _ = reply.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
            close(client)
        }
    }
}
