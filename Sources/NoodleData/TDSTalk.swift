import Foundation
import NIOCore
import NIOSSL
import NIOTLS
import NoodleCore

/// The client's side of the talk: hello, encryption, login, then one statement after another.
final class TDSTalk: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer
    private enum Stage { case hello, encrypting, login, ready, asking, over }
    /// More than anyone looks at. Past this the question is stopped, not the Mac.
    private static let mostBytes = 256 << 20, mostCells = 5_000_000

    private let tls: NIOSSLContext, serverName: String?, mustEncrypt: Bool
    private var context: ChannelHandlerContext?
    private var stage = Stage.hello
    private var arrived = ByteBuffer()
    private var tokens = TDSTokens()
    private var login = ByteBuffer()
    /// The server only encrypts the login, and everything after it is plain.
    private var isLoginOnly = false
    private var packetSize = TDSPacket.firstSize
    private var transaction: UInt64 = 0

    private var promise: EventLoopPromise<TDSAnswer>?
    private var answer = TDSAnswer()
    private var errors: [TDSMessage] = []
    private var isWelcome = false
    private var (limit, size, cells) = (0, 0, 0)
    /// Why the server was told to stop. `isEnough` is no error: the rows that were wanted are here.
    private var stopping: (any Error)?
    private var isEnough = false
    private var timer: Scheduled<Void>?

    init(tls: NIOSSLContext, serverName: String?, mustEncrypt: Bool) { (self.tls, self.serverName, self.mustEncrypt) = (tls, serverName, mustEncrypt) }

    func handlerAdded(context: ChannelHandlerContext) { self.context = context }
    func handlerRemoved(context _: ChannelHandlerContext) { fail(TDSProblem.closed); context = nil }

    // MARK: From the line

    func signIn(_ login: ByteBuffer, _ promise: EventLoopPromise<TDSAnswer>) {
        guard stage == .hello, let context, context.channel.isActive else { promise.fail(TDSProblem.closed); return }
        (self.login, self.promise) = (login, promise)
        send(.hello, TDSLogin.hello(mustEncrypt ? .on : .off))
    }

    func ask(_ sql: String, limit: Int, seconds: Int, _ promise: EventLoopPromise<TDSAnswer>) {
        guard stage == .ready, let context, context.channel.isActive else { promise.fail(TDSProblem.closed); return }
        (self.promise, self.limit, stage) = (promise, limit, .asking)
        (answer, errors, size, cells, stopping, isEnough) = (TDSAnswer(), [], 0, 0, nil, false)
        timer = context.eventLoop.assumeIsolated().scheduleTask(in: .seconds(Int64(seconds))) { [weak self] in self?.stop(TDSLate()) }
        send(.batch, TDSPacket.batch(sql, transaction: transaction))
    }

    /// Asks the server to stop, and waits until it says that it has. One that does not answer is left.
    func stop(_ reason: any Error) {
        guard promise != nil else { return }
        guard stage == .asking else { fail(reason); context?.close(promise: nil); return }
        guard stopping == nil, !isEnough else { return }
        stopping = reason
        askToStop()
    }
    private func askToStop() {
        timer?.cancel()
        timer = context?.eventLoop.assumeIsolated().scheduleTask(in: .seconds(5)) { [weak self] in
            self?.fail(self?.stopping ?? TDSProblem.closed)
            self?.context?.close(promise: nil)
        }
        send(.stop, ByteBuffer())
    }

    // MARK: From the server

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var bytes = unwrapInboundIn(data)
        arrived.writeBuffer(&bytes)
        do {
            while stage != .over, let packet = try TDSPacket.next(&arrived) { try take(packet.content, isLast: packet.isLast) }
            if arrived.readableBytes == 0 { arrived.clear(minimumCapacity: 0) } else { arrived.discardReadBytes() }
        } catch {
            fail(error)
            context.close(promise: nil)
        }
    }

    private func take(_ content: ByteBuffer, isLast: Bool) throws {
        switch stage {
        case .hello:
            guard isLast else { throw TDSProblem.nonsense }
            try agree(try TDSLogin.encryption(content))
        case .login, .asking:
            tokens.add(content)
            while let next = try tokens.next() { try take(next.token, size: next.size) }
            if isLast, tokens.isHalfway { throw TDSProblem.nonsense }
            if isLast { try finish() }
        case .encrypting, .ready, .over: throw TDSProblem.nonsense
        }
    }

    private func agree(_ theirs: TDSLogin.Encryption) throws {
        guard let context else { return }
        switch theirs {
        case .notSupported where mustEncrypt, .off where mustEncrypt: throw TDSProblem.cannotEncrypt
        case .notSupported: sendLogin()
        case .off, .on, .required:
            // Bytes sent before the encryption would later be read as if the server had said them inside it.
            guard arrived.readableBytes == 0 else { throw TDSProblem.nonsense }
            isLoginOnly = theirs == .off
            stage = .encrypting
            let wrapping = try context.pipeline.syncOperations.handler(type: TDSWrapping.self)
            wrapping.isWrapping = true
            try context.pipeline.syncOperations.addHandler(NIOSSLClientHandler(context: tls, serverHostname: serverName), position: .after(wrapping))
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case .handshakeCompleted? = event as? TLSUserEvent, stage == .encrypting {
            (try? context.pipeline.syncOperations.handler(type: TDSWrapping.self))?.isWrapping = false
            // The encryption still works on what it just finished, and may be taken out below.
            context.eventLoop.assumeIsolated().execute { [weak self] in if self?.stage == .encrypting { self?.sendLogin() } }
        }
        context.fireUserInboundEventTriggered(event)
    }

    private func sendLogin() {
        stage = .login
        send(.login, login)
        login = ByteBuffer()
        // Taken out without a goodbye: the server reads the next bytes as plain ones.
        if isLoginOnly, let context, let handler = try? context.pipeline.syncOperations.handler(type: NIOSSLClientHandler.self) { context.pipeline.syncOperations.removeHandler(handler, promise: nil) }
    }

    private func take(_ token: TDSToken, size taken: Int) throws {
        switch token {
        case .columns(let names):
            // One statement has one answer.
            if answer.columns.isEmpty { answer.columns = names } else if stopping == nil, !isEnough { throw TDSProblem.nonsense }
        case .row(let row):
            guard stopping == nil, !isEnough else { return }
            guard answer.rows.count < limit else { isEnough = true; askToStop(); return }
            answer.rows.append(row)
            (size, cells) = (size + taken, cells + row.count)
            guard size <= Self.mostBytes, cells <= Self.mostCells else { throw DataRefusal(String(localized: "This answer is too large to show. Ask for fewer columns or rows.")) }
        case .error(let message): if errors.count < 10 { errors.append(message) }
        case .welcome: isWelcome = true
        case .packetSize(let size): packetSize = size
        case .transaction(let id): transaction = id
        case .elsewhere(let host, let port): if stage == .login { answer.elsewhere = (host, port) }
        case .done(_, let isStopped): if isStopped { isStopHeard = true }
        case .nothing: break
        }
    }
    private var isStopHeard = false

    /// The whole message is here.
    private func finish() throws {
        // The answer was already on its way when the server was asked to stop: that it heard comes in a message after this one.
        if stage == .asking, stopping != nil || isEnough, !isStopHeard { return }
        isStopHeard = false
        timer?.cancel()
        let (promise, wasLogin) = (promise, stage == .login)
        (self.promise, stage) = (nil, .ready)
        if wasLogin, !isWelcome {
            stage = .over
            promise?.fail(errors.isEmpty ? TDSProblem.nonsense : TDSProblem.server(errors))
            context?.close(promise: nil)
        } else if let stopping { promise?.fail(stopping) } else if !errors.isEmpty, !isEnough { promise?.fail(TDSProblem.server(errors)) } else { promise?.succeed(answer) }
        answer = TDSAnswer()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) { fail(error); context.close(promise: nil) }
    func channelInactive(context: ChannelHandlerContext) { fail(TDSProblem.closed); context.fireChannelInactive() }

    private func fail(_ error: any Error) {
        timer?.cancel()
        stage = .over
        let waiting = promise
        (promise, answer) = (nil, TDSAnswer())
        waiting?.fail(stopping ?? error)
    }
    private func send(_ kind: TDSPacket.Kind, _ message: ByteBuffer) { context?.writeAndFlush(wrapOutboundOut(TDSPacket.packets(kind, message, size: packetSize)), promise: nil) }
}

/// The time given to a question is up.
struct TDSLate: Error {}
