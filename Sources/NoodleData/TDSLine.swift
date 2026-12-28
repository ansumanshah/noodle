import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import NoodleCore

/// One connection to SQL Server. One statement at a time; stopping it leaves the connection usable.
final class TDSLine: Sendable {
    private static let threads = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let channel: any Channel
    private let talk: NIOLoopBound<TDSTalk>

    private init(_ channel: any Channel, _ talk: NIOLoopBound<TDSTalk>) { (self.channel, self.talk) = (channel, talk) }
    deinit { channel.close(promise: nil) }
    var isOpen: Bool { channel.isActive }
    func close() { channel.close(promise: nil) }

    /// Signed in, on the server that answers in the end: Azure sends people from its front door to another one.
    static func connect(_ address: DataAddress, onward: Onward) async throws -> (line: TDSLine, host: String) {
        var (host, port) = (address.host, address.port)
        for _ in 0..<4 {
            let line = try await reach(host, port, address)
            guard let next = try await line.signIn(address, server: host) else { return (line, host) }
            line.close()
            // Without a certificate to check, the password would go wherever an unknown server says.
            guard address.tunnel == nil, address.encryption != .off else { throw TDSProblem.nonsense }
            // A named instance after the host is for old ways of finding the port.
            (host, port) = (next.host.split(separator: "\\").first.map(String.init) ?? next.host, next.port)
            try onward(host)
        }
        throw TDSProblem.closed
    }

    private static func reach(_ host: String, _ port: Int, _ address: DataAddress) async throws -> TDSLine {
        var settings = TLSConfiguration.makeClientConfiguration()
        // TDS 7.4 wraps the start of the encryption in its own packets, which only works up to this version.
        settings.maximumTLSVersion = .tlsv12
        if let file = address.certificateFile { settings.trustRoots = .file(file) }
        if address.encryption != .verified { settings.certificateVerification = .none }
        let tls = try NIOSSLContext(configuration: settings)
        // A certificate names a host, never a bare address.
        let isNumber = (try? SocketAddress(ipAddress: host, port: 0)) != nil
        let (channel, talk) = try await ClientBootstrap(group: threads).connectTimeout(.seconds(10)).connect(host: host, port: port) { channel in
            channel.eventLoop.makeCompletedFuture {
                let talk = TDSTalk(tls: tls, serverName: isNumber ? nil : host, mustEncrypt: address.encryption != .off)
                try channel.pipeline.syncOperations.addHandlers([TDSWrapping(), talk])
                return (channel, NIOLoopBound(talk, eventLoop: channel.eventLoop))
            }
        }
        return TDSLine(channel, talk)
    }

    private func signIn(_ address: DataAddress, server: String) async throws -> (host: String, port: Int)? {
        let login = try TDSLogin.login(user: address.user, password: address.password ?? "", server: server, database: address.database)
        // Something that takes the connection and never says a word is no SQL Server.
        let late = channel.eventLoop.scheduleTask(in: .seconds(15)) { [channel] in channel.close(promise: nil) }
        defer { late.cancel() }
        return try await onLoop { $0.signIn(login, $1) }.elsewhere
    }

    /// What one statement answers, at most `limit` rows. It ends early when the task is cancelled or the time is up.
    func ask(_ sql: String, limit: Int, seconds: Int) async throws -> TDSAnswer { try await onLoop { $0.ask(sql, limit: limit, seconds: seconds, $1) } }

    private func onLoop(_ start: @escaping @Sendable (TDSTalk, EventLoopPromise<TDSAnswer>) -> Void) async throws -> TDSAnswer {
        try Task.checkCancellation()
        let promise = channel.eventLoop.makePromise(of: TDSAnswer.self)
        return try await withTaskCancellationHandler {
            channel.eventLoop.execute { [talk] in start(talk.value, promise) }
            // Cancelled before there was anything to stop.
            if Task.isCancelled { channel.eventLoop.execute { [talk] in talk.value.stop(CancellationError()) } }
            return try await promise.futureResult.get()
        } onCancel: { channel.eventLoop.execute { [talk] in talk.value.stop(CancellationError()) } }
    }
}

struct TDSAnswer: Sendable {
    var columns: [String] = []
    var rows: [[JSONValue]] = []
    var elsewhere: (host: String, port: Int)?
}

/// While the encryption is agreed on, its bytes travel inside TDS packets. After that TDS travels inside the encryption, and this only passes bytes on.
final class TDSWrapping: ChannelDuplexHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer
    var isWrapping = false
    private var arrived = ByteBuffer()

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var bytes = unwrapInboundIn(data)
        guard isWrapping else { context.fireChannelRead(data); return }
        arrived.writeBuffer(&bytes)
        do {
            // Reading one piece can end the wrapping.
            while isWrapping, let packet = try TDSPacket.next(&arrived) { context.fireChannelRead(wrapInboundOut(packet.content)) }
        } catch { context.fireErrorCaught(error); return }
        if !isWrapping, arrived.readableBytes > 0 {
            let rest = arrived
            arrived = ByteBuffer()
            context.fireChannelRead(wrapInboundOut(rest))
        }
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        guard isWrapping else { context.write(data, promise: promise); return }
        context.write(wrapOutboundOut(TDSPacket.packets(.hello, unwrapOutboundIn(data))), promise: promise)
    }
}
