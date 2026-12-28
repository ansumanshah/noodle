import Synchronization

/// What a reader has to say about the rows it gives, such as values it had to leave out. Whoever shows the answer listens.
final class DataNotes: Sendable {
    @TaskLocal static var current: DataNotes?
    private let heard = Mutex<[String]>([])
    var all: [String] { heard.withLock { $0 } }
    func add(_ note: String) { heard.withLock { $0.append(note) } }
}
