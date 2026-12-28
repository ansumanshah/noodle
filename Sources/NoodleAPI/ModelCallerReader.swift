import NIOCore
import NoodleEngine

/// Reads the line the relay writes before a container's first byte, tells `ModelRunnerGuard`, and steps aside.
/// Only this daemon can open the socket it sits on.
final class ModelCallerReader: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    /// Carries the caller from the guard to the routes. The guard always sets or removes it, so a client cannot.
    static let header = "x-noodle-caller"
    private var held: ByteBuffer?
    private var done = false

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !done else { return context.fireChannelRead(data) }
        var bytes = unwrapInboundIn(data)
        if held?.writeBuffer(&bytes) == nil { held = bytes }
        guard var buffer = held else { return }
        guard let end = buffer.readableBytesView.firstIndex(of: 10) else {
            if buffer.readableBytes >= ModelCaller.longestLine { context.close(promise: nil) }
            return
        }
        let line = buffer.readString(length: end - buffer.readerIndex) ?? ""
        buffer.moveReaderIndex(forwardBy: 1)
        guard let caller = ModelCaller(text: line) else { return context.close(promise: nil) }
        done = true
        held = nil
        context.fireUserInboundEventTriggered(caller)
        if buffer.readableBytes > 0 { context.fireChannelRead(wrapInboundOut(buffer)) }
        context.pipeline.syncOperations.removeHandler(self, promise: nil)
    }
}
