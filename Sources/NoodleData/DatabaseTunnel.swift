import Foundation
import NIOCore
import NIOPosix
import NoodleCore

extension DataAddress {
    /// Keep the published address for the Keychain, policy, audit and display. Only a reader
    /// uses the private listener. Each reconnect needs a new confirmed stream from the engine.
    public func bound(to id: String, socket: String) async throws -> DataAddress {
        let ports = DataNearby.ports.filter { $0.value == kind }.keys.sorted()
        guard host == "127.0.0.1", hosts.count <= 1, !isCluster, !ports.isEmpty,
              !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw DataRefusal(String(localized: "Reconnect to the original database container in Noodle."))
        }
        if let tunnel, tunnel.id == id, tunnel.socket == socket { return self }
        var result = self
        result.tunnel = try await DatabaseTunnel(id: id, socket: socket, published: port, inside: ports)
        return result
    }

    var transport: DataAddress {
        guard let tunnel else { return self }
        var value = DataAddress(kind: kind, text: text, host: host, port: tunnel.port, user: user, password: password,
                                database: database, encryption: encryption, certificateFile: certificateFile,
                                hosts: kind == .mongodb ? ["127.0.0.1:\(tunnel.port)"] : [], options: options)
        value.tunnel = tunnel
        return value
    }
}

/// The native database drivers expect TCP. Keep an exclusive, ephemeral loopback listener
/// for their lifetime and forward only over the engine's Unix socket, never the published port.
final class DatabaseTunnel: Sendable, Equatable {
    private typealias Pipe = NIOAsyncChannel<ByteBuffer, ByteBuffer>
    let id: String, socket: String, port: Int
    private let task: Task<Void, Never>
    private let server: any Channel
    static func == (a: DatabaseTunnel, b: DatabaseTunnel) -> Bool { a.id == b.id && a.socket == b.socket }

    init(id: String, socket: String, published: Int, inside: [Int]) async throws {
        self.id = id
        self.socket = socket
        let query = inside.map { "&inside=\($0)" }.joined()
        let path = "/containers/\(id)/noodle/database?port=\(published)\(query)"
        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .bind(host: "127.0.0.1", port: 0) { channel in
                channel.eventLoop.makeCompletedFuture { try Pipe(wrappingChannelSynchronously: channel) }
            }
        server = listener.channel
        port = listener.channel.localAddress!.port!
        NoodleOwnedPorts.shared.claim(port)
        task = Task {
            try? await listener.executeThenClose { inbound in
                await withDiscardingTaskGroup { group in
                    defer { group.cancelAll() }
                    do {
                        for try await client in inbound {
                            group.addTask { try? await Self.forward(client, socket: socket, path: path) }
                        }
                    } catch {}
                }
            }
        }
    }

    deinit {
        server.close(promise: nil)
        task.cancel()
        NoodleOwnedPorts.shared.release(port)
    }

    private static func forward(_ client: Pipe, socket: String, path: String) async throws {
        try await client.executeThenClose { requests, replies in
            let engine = try await ClientBootstrap(group: client.channel.eventLoop).connectTimeout(.seconds(5))
                .connect(unixDomainSocketPath: socket) { channel in
                    channel.eventLoop.makeCompletedFuture { try Pipe(wrappingChannelSynchronously: channel) }
                }
            try await engine.executeThenClose { incoming, outgoing in
                let timeout = engine.channel.eventLoop.scheduleTask(in: .seconds(12)) { engine.channel.close(promise: nil) }
                defer { timeout.cancel() }
                try await outgoing.write(ByteBuffer(string: "POST \(path) HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: noodle-database\r\nContent-Length: 0\r\n\r\n"))
                try await withThrowingTaskGroup(of: Void.self) { group in
                    defer { client.channel.close(promise: nil); engine.channel.close(promise: nil); group.cancelAll() }
                    var header = Data(), connected = false
                    for try await bytes in incoming {
                        if connected { try await replies.write(bytes); continue }
                        header.append(contentsOf: bytes.readableBytesView)
                        guard let end = header.range(of: Data("\r\n\r\n".utf8)) else {
                            if header.count > 8192 { return }
                            continue
                        }
                        let lines = String(decoding: header[..<end.lowerBound], as: UTF8.self).lowercased().components(separatedBy: "\r\n")
                        guard lines.first?.hasPrefix("http/1.1 101 ") == true, lines.contains("upgrade: noodle-database") else { return }
                        timeout.cancel()
                        connected = true
                        // A server-first protocol such as MySQL can send a greeting with the upgrade.
                        if end.upperBound != header.endIndex { try await replies.write(ByteBuffer(bytes: header[end.upperBound...])) }
                        header = Data()
                        group.addTask {
                            defer { engine.channel.close(promise: nil) }
                            for try await bytes in requests { try await outgoing.write(bytes) }
                        }
                    }
                }
            }
        }
    }
}
