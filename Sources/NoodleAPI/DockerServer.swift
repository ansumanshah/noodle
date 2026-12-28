import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NoodleEngine

/// The Docker Engine API on a unix socket. One or two event-loop threads, no timers.
public final class DockerServer: @unchecked Sendable {
    public let socketPath: String
    /// Guest containers reach the API through this socket only, so the router can refuse Noodle's own routes there.
    public let guestSocketPath: String?
    /// A listening socket at `socketPath` that launchd made and keeps. The server neither replaces nor removes it.
    private let boundSocket: Int32?
    private let engine: Engine
    private let group: MultiThreadedEventLoopGroup
    private var channel: Channel?
    private var guestChannel: Channel?
    private var modelServer: ModelRunnerServer?
    private let connections = HTTPConnections()
    private let finder: FinderServer

    public init(engine: Engine, socketPath: String, guestSocketPath: String? = nil, threads: Int = 1, boundSocket: Int32? = nil) {
        self.engine = engine
        self.finder = FinderServer(engine: engine)
        self.socketPath = socketPath
        self.guestSocketPath = guestSocketPath
        self.boundSocket = boundSocket
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: max(1, min(threads, 2)))
    }

    public func start() async throws {
        let runner = DockerModelRunner(home: engine.paths.root)
        let models = ModelRunnerServer(engine: engine, group: group, runner: runner)
        modelServer = models
        await engine.setModelRunnerOpener { [weak models] in _ = try? await models?.connection() }
        await engine.setModelBridgeObserver { [weak models] active in await models?.refreshBridges(active: active) }
        var table = Handlers(engine: engine, modelConnection: { try await models.connection() }, finder: finder).routes(modelRunner: runner)
        table.get("noodle/model-runner/connection") { _, writer in try await writer.json(try await models.connection()) }
        table.get("noodle/models/projects") { [engine] _, writer in
            // Opens the API first: without its key the engine cannot tell which projects asked for a model.
            _ = try await models.connection()
            try await writer.json(try await engine.modelProjects())
        }
        table.post("noodle/models/projects") { [engine] request, writer in
            struct Choice: Decodable { var name: String; var folder: String; var allowed: Bool }
            guard let choice = try await request.json(Choice.self), !choice.name.isEmpty else { throw APIError(status: 400, message: "name, folder and allowed are required") }
            try await engine.setModelAccess(.init(name: choice.name, folder: choice.folder), allowed: choice.allowed)
            try await writer.empty(.noContent)
        }
        let router = Router(table: table)
        channel = try await listen(socketPath, router: router, relayed: false, bound: boundSocket)
        if let guestSocketPath { guestChannel = try await listen(guestSocketPath, router: router, relayed: true) }
    }

    private func listen(_ path: String, router: Router, relayed: Bool, bound: Int32? = nil) async throws -> Channel {
        let connections = self.connections
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 256)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in
                guard connections.add(channel) else { return channel.close() }
                return channel.eventLoop.makeCompletedFuture {
                    let decoder = ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes))
                    let encoder = HTTPResponseEncoder()
                    let parts = PipelineParts(decoder: decoder, encoder: encoder)
                    let handler = HTTPHandler(router: router, parts: parts, connections: connections, relayed: relayed)
                    parts.handler = handler
                    try channel.pipeline.syncOperations.addHandlers([decoder, encoder, handler])
                }
            }
        if let bound { return try await bootstrap.withBoundSocket(bound).get() }
        // A link to the socket launchd holds, left from an engine that launchd started.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil { unlink(path) }
        let ch = try await bootstrap.bind(unixDomainSocketPath: path, cleanupExistingSocketFile: true).get()
        chmod(path, 0o600)
        return ch
    }

    /// Close the listener and clients before the engine is shut down.
    public func stopAccepting() async {
        await finder.unmountForShutdown()
        await engine.setModelRunnerOpener(nil)
        await engine.setModelBridgeObserver(nil)
        await modelServer?.stop()
        modelServer = nil
        let clients = connections.beginShutdown()
        // launchd's socket stays open and turns clients away: a connection left waiting in it would start the engine again.
        for ch in [boundSocket == nil ? channel : nil, guestChannel].compactMap({ $0 }) { try? await ch.close().get() }
        guestChannel = nil
        if boundSocket == nil { channel = nil; unlink(socketPath) }
        if let guestSocketPath { unlink(guestSocketPath) }
        for client in clients { try? await client.close().get() }
        connections.cancelTasks()
    }

    /// Drain request callbacks while event loops are still available.
    public func stop() async {
        let tasks = connections.activeTasks()
        for task in tasks { await task.value }
        for loop in connections.eventLoops() { try? await loop.submit {}.get() }
        try? await group.shutdownGracefully()
    }
}

/// Tracks clients and their request tasks, including requests that hijack their HTTP pipeline.
final class HTTPConnections: @unchecked Sendable {
    private let lock = NSLock()
    private var shuttingDown = false
    private var clients: [ObjectIdentifier: Channel] = [:]
    private var loops: [ObjectIdentifier: EventLoop] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]

    func add(_ channel: Channel) -> Bool {
        lock.lock()
        guard !shuttingDown else { lock.unlock(); return false }
        clients[ObjectIdentifier(channel)] = channel
        loops[ObjectIdentifier(channel.eventLoop)] = channel.eventLoop
        lock.unlock()
        channel.closeFuture.whenComplete { [weak self] _ in self?.remove(channel) }
        return true
    }
    private func remove(_ channel: Channel) {
        lock.lock(); defer { lock.unlock() }
        clients.removeValue(forKey: ObjectIdentifier(channel))
    }
    func addTask(_ task: Task<Void, Never>, id: UUID) {
        lock.lock(); defer { lock.unlock() }
        tasks[id] = task
        if shuttingDown { task.cancel() }
    }
    func removeTask(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        tasks.removeValue(forKey: id)
    }
    func beginShutdown() -> [Channel] {
        lock.lock(); defer { lock.unlock() }
        shuttingDown = true
        return Array(clients.values)
    }
    func cancelTasks() {
        lock.lock(); let pending = Array(tasks.values); lock.unlock()
        for task in pending { task.cancel() }
    }
    func activeTasks() -> [Task<Void, Never>] {
        lock.lock(); defer { lock.unlock() }
        return Array(tasks.values)
    }
    func eventLoops() -> [EventLoop] {
        lock.lock(); defer { lock.unlock() }
        return Array(loops.values)
    }
}
