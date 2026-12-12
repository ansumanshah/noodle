import Darwin
import Foundation
import Network
import Security

extension TLSSession {
    // MARK: - Encrypted socket relay

    /// Bytes in flight in each direction and which side has reached EOF.
    private struct PumpState {
        var toLocal: Data
        var toClient = Data()
        var clientEOF = false, localEOF = false, localShut = false
        var scratch = [UInt8](repeating: 0, count: 64 * 1024)
    }

    func pump(local: Int32, wake: Int32, prefix: Data, deadline: DispatchTime) {
        var pump = PumpState(toLocal: prefix)
        while true {
            let state = queue.sync { (ready, failed) }
            if state.1 { return }
            if !state.0, DispatchTime.now() >= deadline { return }
            guard Self.flush(&pump.toLocal, to: local), Self.flush(&pump.toClient, to: tls) else { return }
            if pump.clientEOF, pump.toLocal.isEmpty, !pump.localShut { shutdown(local, SHUT_WR); pump.localShut = true }
            if pump.localEOF, pump.toClient.isEmpty { return }
            var fds = pollSet(pump, local: local, wake: wake)
            let now = DispatchTime.now()
            if !state.0, now >= deadline { return }
            let timeout: Int32 = state.0 ? -1 : Int32(min((deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000 + 1, UInt64(Int32.max)))
            let count = poll(&fds, 3, timeout)
            if count < 0 {
                if errno == EINTR { continue }
                return
            }
            if count == 0 { return }
            if fds[2].revents != 0 { while Darwin.read(wake, &pump.scratch, pump.scratch.count) > 0 {} }
            if fds.contains(where: { $0.revents & Int16(POLLERR | POLLNVAL) != 0 }) { return }
            guard readReady(fds, &pump) else { return }
        }
    }

    /// Writes as much of `buffer` as `fd` accepts. False when the descriptor failed for good.
    private static func flush(_ buffer: inout Data, to fd: Int32) -> Bool {
        guard !buffer.isEmpty else { return true }
        let n = buffer.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        if n > 0 {
            buffer.removeFirst(n)
        } else if n < 0, errno != EAGAIN, errno != EINTR {
            return false
        }
        return true
    }

    /// Poll set for the client (TLS), local and wake descriptors, asking only for events the buffers allow.
    private func pollSet(_ pump: PumpState, local: Int32, wake: Int32) -> [pollfd] {
        var fds = [pollfd(fd: tls, events: 0, revents: 0), pollfd(fd: local, events: 0, revents: 0), pollfd(fd: wake, events: Int16(POLLIN), revents: 0)]
        if !pump.clientEOF, pump.toLocal.count < Self.cap { fds[0].events |= Int16(POLLIN) }
        if !pump.toClient.isEmpty { fds[0].events |= Int16(POLLOUT) }
        if !pump.localEOF, pump.toClient.count < Self.cap { fds[1].events |= Int16(POLLIN) }
        if !pump.toLocal.isEmpty { fds[1].events |= Int16(POLLOUT) }
        // An EOF descriptor with no requested events must not spin on POLLHUP.
        for index in 0...1 where fds[index].events == 0 { fds[index].fd = -1 }
        return fds
    }

    /// Reads from every readable side that has room. False when a read failed for good.
    private func readReady(_ fds: [pollfd], _ pump: inout PumpState) -> Bool {
        for index in 0...1 where fds[index].revents & Int16(POLLIN | POLLHUP) != 0 {
            let blocked = index == 0 ? pump.clientEOF || pump.toLocal.count >= Self.cap : pump.localEOF || pump.toClient.count >= Self.cap
            if blocked { continue }
            let n = Darwin.read(fds[index].fd, &pump.scratch, pump.scratch.count)
            if n > 0 {
                if index == 0 { pump.toLocal.append(contentsOf: pump.scratch.prefix(n)) } else { pump.toClient.append(contentsOf: pump.scratch.prefix(n)) }
            } else if n == 0 {
                if index == 0 { pump.clientEOF = true } else { pump.localEOF = true }
            } else if errno != EAGAIN, errno != EINTR {
                return false
            }
        }
        return true
    }
}
