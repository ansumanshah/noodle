import Foundation

/// Calls `action` on Ctrl-C, TERM or a closed terminal instead of ending the process, until `cancel`.
/// The signals stay ignored after `cancel`; `restore` also puts the old handlers back.
struct StopSignals {
    private let watched: [(number: Int32, previous: sig_t?, source: DispatchSourceSignal)]

    init(_ numbers: [Int32] = [SIGINT, SIGTERM, SIGHUP], _ action: @escaping @Sendable (Int32) -> Void) {
        watched = numbers.map { number in
            let previous = signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { action(number) }
            source.resume()
            return (number, previous, source)
        }
    }

    func cancel() { watched.forEach { $0.source.cancel() } }
    func restore() { cancel(); watched.forEach { signal($0.number, $0.previous) } }
}
