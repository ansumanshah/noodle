import Foundation

/// One serial background writer. A write in flight leaves at most one newer pending snapshot.
final class ModelChatWriter: @unchecked Sendable {
    private let file: URL
    private let queue = DispatchQueue(label: "noodle.model-chat-writer", qos: .utility)
    private let lock = NSLock()
    private var pending: Data?
    private var scheduled = false
    private let finished: @Sendable (Bool) -> Void

    private let paused: @Sendable () -> Bool

    init(file: URL, paused: @escaping @Sendable () -> Bool = { ModelChatPersistence.paused }, finished: @escaping @Sendable (Bool) -> Void) {
        self.file = file
        self.paused = paused
        self.finished = finished
    }

    func enqueue(_ data: Data) {
        lock.lock()
        pending = data
        let start = !scheduled
        scheduled = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    /// Returns at once while the data folder moves; the queued save runs when the move ends.
    func flush() { if !paused() { queue.sync { drain() } } }

    private func drain() {
        while true {
            while paused() { Thread.sleep(forTimeInterval: 0.1) }
            lock.lock()
            guard let data = pending else {
                scheduled = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            let written = (try? ModelChatPersistence.write(data, to: file)) != nil
            if !written, paused() {
                // A data folder move began between the check above and the write: keep the save for when it ends.
                lock.lock()
                if pending == nil { pending = data }
                lock.unlock()
                continue
            }
            finished(written)
        }
    }
}
