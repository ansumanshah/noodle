import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import NIOTLS
import os
@testable import NoodleData

/// A server that says what SQL Server would say, so that the whole line is tested: hello, encryption inside packets, login, statements, stopping.
/// It shares only the wrapping of the encryption with the client.
final class PretendSQLServer: Sendable {
    struct Heard: Sendable { var batches: [String] = [], transactions: [UInt64] = [], stops = 0, wasLoginEncrypted = false, wasBatchEncrypted = false }
    let heard = OSAllocatedUnfairLock(initialState: Heard())
    private let channel: any Channel
    var port: Int { channel.localAddress?.port ?? 0 }

    init(_ encryption: TDSLogin.Encryption, certificate: (cert: String, key: String)?, login: [UInt8] = Made.welcome + Made.done(), extra: [UInt8] = [], answer: @escaping @Sendable (String) -> [UInt8]? = { _ in Made.done() }) async throws {
        let tls = try certificate.map { files in
            try NIOSSLContext(configuration: .makeServerConfiguration(certificateChain: NIOSSLCertificate.fromPEMFile(files.cert).map { .certificate($0) }, privateKey: .privateKey(NIOSSLPrivateKey(file: files.key, format: .pem))))
        }
        channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton).childChannelInitializer { [heard] channel in
            channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandlers([TDSWrapping(), Talk(encryption, tls, login, extra, answer, heard)]) }
        }.bind(host: "127.0.0.1", port: 0).get()
    }
    func close() async { try? await channel.close() }

    static func certificate() throws -> (cert: String, key: String) { try made.get() }
    /// A certificate for `localhost` that nobody else trusts, made once a run.
    private static let made = Result { try makeCertificate() }
    private static func makeCertificate() throws -> (cert: String, key: String) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "noodle-pretend-sql-server")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = (cert: folder.appending(path: "cert").path, key: folder.appending(path: "key").path), run = Process()
        run.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        run.arguments = ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost", "-keyout", files.key, "-out", files.cert]
        run.standardError = FileHandle.nullDevice
        try run.run()
        run.waitUntilExit()
        return files
    }

    private final class Talk: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer
        private let encryption: TDSLogin.Encryption, tls: NIOSSLContext?, login: [UInt8], extra: [UInt8], answer: @Sendable (String) -> [UInt8]?, heard: OSAllocatedUnfairLock<Heard>
        private var arrived = ByteBuffer(), message = ByteBuffer(), isEncrypted = false

        init(_ encryption: TDSLogin.Encryption, _ tls: NIOSSLContext?, _ login: [UInt8], _ extra: [UInt8], _ answer: @escaping @Sendable (String) -> [UInt8]?, _ heard: OSAllocatedUnfairLock<Heard>) {
            (self.encryption, self.tls, self.login, self.extra, self.answer, self.heard) = (encryption, tls, login, extra, answer, heard)
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var bytes = unwrapInboundIn(data)
            arrived.writeBuffer(&bytes)
            while let length = arrived.getInteger(at: arrived.readerIndex + 2, as: UInt16.self), arrived.readableBytes >= Int(length), var packet = arrived.readSlice(length: Int(length)) {
                let kind = packet.readInteger(as: UInt8.self), isLast = packet.readInteger(as: UInt8.self) == 1
                packet.moveReaderIndex(forwardBy: 6)
                message.writeBuffer(&packet)
                guard isLast else { continue }
                let whole = message
                message = ByteBuffer()
                try? take(kind ?? 0, whole, context)
            }
        }

        private func take(_ kind: UInt8, _ message: ByteBuffer, _ context: ChannelHandlerContext) throws {
            let pipeline = context.pipeline.syncOperations
            switch kind {
            case 0x12:
                var hello = TDSPacket.packets(.answer, TDSLogin.hello(encryption), size: 512)
                hello.writeBytes(extra)
                context.writeAndFlush(wrapOutboundOut(hello), promise: nil)
                guard encryption != .notSupported, let tls else { return }
                let wrapping = try pipeline.handler(type: TDSWrapping.self)
                wrapping.isWrapping = true
                try pipeline.addHandler(NIOSSLServerHandler(context: tls), position: .after(wrapping))
            case 0x10:
                heard.withLock { [isEncrypted] in $0.wasLoginEncrypted = isEncrypted }
                // Only the login was encrypted. What follows is plain.
                if encryption == .off {
                    isEncrypted = false
                    pipeline.removeHandler(try pipeline.handler(type: NIOSSLServerHandler.self), promise: nil)
                }
                say(login, context)
            case 0x01:
                let sql = message.getSlice(at: message.readerIndex + 22, length: message.readableBytes - 22)?.utf16 ?? ""
                let transaction = message.getInteger(at: message.readerIndex + 10, endianness: .little, as: UInt64.self) ?? 0
                heard.withLock { [isEncrypted] in $0.batches.append(sql); $0.transactions.append(transaction); $0.wasBatchEncrypted = isEncrypted }
                if sql.contains("ProductMajorVersion") {
                    say(Made.columns([(Made.int, ""), (Made.int, ""), (Made.text, "")]) + [0xD1] + Made.int(16) + Made.int(3) + Made.text("16.0.1") + Made.done(), context)
                } else if sql.hasSuffix("begin transaction") { say(Made.began(99) + Made.done(), context) } else if sql.hasPrefix("if @@trancount") { say(Made.ended + Made.done(), context) } else if let said = answer(sql) { say(said, context) }
            case 0x06:
                heard.withLock { $0.stops += 1 }
                say(Made.done(0x20), context)
            default: break
            }
        }
        private func say(_ bytes: [UInt8], _ context: ChannelHandlerContext) { context.writeAndFlush(wrapOutboundOut(TDSPacket.packets(.answer, ByteBuffer(bytes: bytes), size: 512)), promise: nil) }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            guard case .handshakeCompleted? = event as? TLSUserEvent else { return }
            isEncrypted = true
            (try? context.pipeline.syncOperations.handler(type: TDSWrapping.self))?.isWrapping = false
        }
        func errorCaught(context: ChannelHandlerContext, error _: any Error) { context.close(promise: nil) }
    }
}
