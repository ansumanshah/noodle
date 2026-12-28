import Foundation
import NIOCore
import NIOPosix
import NIOSSL

/// What a Redis server answers.
enum RedisReply: Sendable, Equatable {
    case text(String), int(Int64), list([RedisReply]), missing, refused(String)
    /// Bytes that are not text.
    case bytes

    var string: String? { switch self { case .text(let text): text; case .int(let number): String(number); default: nil } }
    var int: Int64? { switch self { case .int(let number): number; case .text(let text): Int64(text); default: nil } }
    var items: [RedisReply] { if case .list(let items) = self { items } else { [] } }
}

/// One connection. Commands go out together and the answers come back in the same order, so a thousand keys cost one trip.
final class RedisLine: Sendable {
    private static let threads = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    /// Everything Noodle ever sends. None of these changes anything, and nothing else gets out.
    private static let reading: Set<String> = ["HELLO", "AUTH", "SELECT", "INFO", "ACL", "DBSIZE", "SCAN", "TYPE", "PTTL", "MEMORY", "GETRANGE", "HLEN", "HGETALL", "HMGET", "HSCAN",
                                               "LLEN", "LRANGE", "SCARD", "SSCAN", "ZCARD", "ZRANGE", "XLEN", "XRANGE", "JSON.GET"]
    private static let readingACL: Set<String> = ["WHOAMI", "GETUSER"]

    private let channel: any Channel
    private let answers: NIOLoopBound<Answers>

    private init(_ channel: any Channel, _ answers: NIOLoopBound<Answers>) { (self.channel, self.answers) = (channel, answers) }
    deinit { channel.close(promise: nil) }
    var isOpen: Bool { channel.isActive }
    func close() { channel.close(promise: nil) }

    static func connect(_ address: DataAddress) async throws -> RedisLine {
        var tls: NIOSSLContext?
        if address.encryption != .off {
            var settings = TLSConfiguration.makeClientConfiguration()
            if let file = address.certificateFile { settings.trustRoots = .file(file) }
            if address.encryption == .unverified { settings.certificateVerification = .none }
            tls = try NIOSSLContext(configuration: settings)
        }
        let isNumber = (try? SocketAddress(ipAddress: address.host, port: 0)) != nil
        let (channel, answers) = try await ClientBootstrap(group: threads).connectTimeout(.seconds(10)).connect(host: address.host, port: address.port) { [tls] channel in
            channel.eventLoop.makeCompletedFuture {
                if let tls { try channel.pipeline.syncOperations.addHandler(NIOSSLClientHandler(context: tls, serverHostname: isNumber ? nil : address.host)) }
                let answers = Answers()
                try channel.pipeline.syncOperations.addHandlers([ByteToMessageHandler(RedisDecoder()), answers])
                return (channel, NIOLoopBound(answers, eventLoop: channel.eventLoop))
            }
        }
        return RedisLine(channel, answers)
    }

    func ask(_ commands: [[String]]) async throws -> [RedisReply] {
        guard !commands.isEmpty else { return [] }
        var bytes = channel.allocator.buffer(capacity: commands.count * 48)
        for command in commands {
            guard let name = command.first, Self.reading.contains(name), name != "ACL" || command.count > 1 && Self.readingACL.contains(command[1]) else { throw DataRefusal("Noodle only reads.") }
            bytes.writeString("*\(command.count)\r\n")
            for word in command { bytes.writeString("$\(word.utf8.count)\r\n"); bytes.writeString(word); bytes.writeString("\r\n") }
        }
        let asked = channel.eventLoop.makePromise(of: [RedisReply].self)
        return try await withTaskCancellationHandler {
            channel.eventLoop.execute { [channel, answers, bytes] in
                guard channel.isActive else { asked.fail(ChannelError.ioOnClosedChannel); return }
                answers.value.expect(commands.count, asked)
                channel.writeAndFlush(bytes, promise: nil)
            }
            do { return try await asked.futureResult.get() } catch { throw Task.isCancelled ? CancellationError() : error }
        } onCancel: { [channel] in channel.close(promise: nil) }
    }

    /// Gives every answer to the question it belongs to.
    private final class Answers: ChannelInboundHandler {
        typealias InboundIn = RedisReply
        private var waiting = CircularBuffer<(left: Int, promise: EventLoopPromise<[RedisReply]>)>()
        private var made: [RedisReply] = []

        func expect(_ count: Int, _ promise: EventLoopPromise<[RedisReply]>) { waiting.append((count, promise)) }
        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard !waiting.isEmpty else { context.close(promise: nil); return }
            made.append(unwrapInboundIn(data))
            guard made.count == waiting[waiting.startIndex].left else { return }
            let done = made
            made = []
            waiting.removeFirst().promise.succeed(done)
        }
        func errorCaught(context: ChannelHandlerContext, error: any Error) { fail(error); context.close(promise: nil) }
        func channelInactive(context: ChannelHandlerContext) { fail(ChannelError.eof); context.fireChannelInactive() }
        private func fail(_ error: any Error) {
            made = []
            while let next = waiting.popFirst() { next.promise.fail(error) }
        }
    }
}

/// The Redis protocol, version 2. It keeps its place inside a long list, so a big answer in many pieces is read once.
struct RedisDecoder: ByteToMessageDecoder {
    typealias InboundOut = RedisReply
    struct Nonsense: Error {}
    private static let biggest = 64 << 20
    private var open: [(left: Int, items: [RedisReply])] = []

    mutating func decode(context: ChannelHandlerContext, buffer: inout ByteBuffer) throws -> DecodingState {
        guard let reply = try next(&buffer) else { return .needMoreData }
        context.fireChannelRead(wrapInboundOut(reply))
        return .continue
    }
    mutating func decodeLast(context: ChannelHandlerContext, buffer: inout ByteBuffer, seenEOF _: Bool) throws -> DecodingState { try decode(context: context, buffer: &buffer) }

    /// nil until a whole answer is there.
    mutating func next(_ buffer: inout ByteBuffer) throws -> RedisReply? {
        while let one = try value(&buffer) {
            guard var reply = one.reply else { continue }
            while let last = open.indices.last {
                open[last].items.append(reply)
                open[last].left -= 1
                guard open[last].left == 0 else { break }
                reply = .list(open.removeLast().items)
            }
            if open.isEmpty { return reply }
        }
        return nil
    }

    /// One value, or the start of a list, which gives no reply yet.
    private mutating func value(_ buffer: inout ByteBuffer) throws -> (reply: RedisReply?, Void)? {
        let start = buffer.readerIndex
        guard let end = buffer.readableBytesView.firstIndex(of: UInt8(ascii: "\n")) else {
            guard buffer.readableBytes < 1 << 16 else { throw Nonsense() }
            return nil
        }
        guard end - start >= 2, let kind = buffer.readInteger(as: UInt8.self), let line = buffer.readString(length: end - start - 2) else { throw Nonsense() }
        buffer.moveReaderIndex(forwardBy: 2)
        switch kind {
        case UInt8(ascii: "+"): return (.text(line), ())
        case UInt8(ascii: "-"): return (.refused(line), ())
        case UInt8(ascii: ":"):
            guard let number = Int64(line) else { throw Nonsense() }
            return (.int(number), ())
        case UInt8(ascii: "$"):
            guard let size = Int(line), size <= Self.biggest else { throw Nonsense() }
            guard size >= 0 else { return (.missing, ()) }
            guard buffer.readableBytes >= size + 2 else { buffer.moveReaderIndex(to: start); return nil }
            let text = String(validating: buffer.readableBytesView.prefix(size), as: UTF8.self)
            buffer.moveReaderIndex(forwardBy: size + 2)
            return (text.map { .text($0) } ?? .bytes, ())
        case UInt8(ascii: "*"):
            // No question of Noodle's own brings back as many values as this.
            guard let count = Int(line), count <= 1 << 20, open.count < 16 else { throw Nonsense() }
            if count < 0 { return (.missing, ()) }
            if count == 0 { return (.list([]), ()) }
            open.append((count, []))
            return (nil, ())
        default: throw Nonsense()
        }
    }
}
