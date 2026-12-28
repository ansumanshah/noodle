import NoodleCore
import Synchronization

/// Asked before following a server to another one. Throws when the company does not allow that one.
typealias Onward = @Sendable (_ host: String) throws -> Void

extension DataAddress {
    /// Every server this address names.
    var servers: [String] {
        if kind == .sqlite { return [CompanySettings.files] }
        return hosts.isEmpty ? [host] : hosts.map { Self.host($0)?.name ?? $0 }
    }

    private func allowed(by settings: CompanySettings) -> Bool {
        kind == .sqlite ? settings.allows(databaseHosts: servers) : settings.allowsNetworkDatabases(servers)
    }

    /// The one way in for the app, a command and an agent: asks what the company allows, and leaves a line in the record either way.
    public func open(by opener: DatabaseOpening.Opener, record: DatabaseRecord = .live) throws -> any DataReader {
        let settings = CompanySettings.current
        let refusal: CompanyRefusal? = if opener != .app, settings.areDatabaseCommandsOff { .databaseCommands }
            else if !allowed(by: settings) { .database(description) } else { nil }
        record.add(DatabaseOpening(by: opener, kind: kind.name, host: hosts.count > 1 ? servers.joined(separator: ", ") : host, database: recordedName, allowed: refusal == nil))
        if let refusal { throw refusal }
        return transport.reader(onward: onward(by: opener, record: record))
    }

    /// Servers this address did not name get the same question and a line of their own, once each.
    func onward(by opener: DatabaseOpening.Opener, record: DatabaseRecord) -> Onward {
        let seen = Seen(servers)
        return { [self] host in
            let settings = CompanySettings.current
            let commandsOff = opener != .app && settings.areDatabaseCommandsOff
            let isAllowed = !commandsOff && settings.allowsNetworkDatabases([host])
            // A refusal must not hide the first opening after a policy change.
            if !isAllowed || seen.hosts.withLock({ $0.insert(host).inserted }) {
                record.add(DatabaseOpening(by: opener, kind: kind.name, host: host, database: recordedName, allowed: isAllowed))
            }
            if commandsOff { throw CompanyRefusal.databaseCommands }
            guard isAllowed else { throw CompanyRefusal.database("\(database.isEmpty ? kind.name : database) on \(host)") }
        }
    }
    /// Redis numbers its databases, and a bare 0 says nothing in a list.
    private var recordedName: String { kind == .redis && !database.isEmpty ? "database \(database)" : database }
    private final class Seen: Sendable {
        let hosts: Mutex<Set<String>>
        init(_ hosts: [String]) { self.hosts = Mutex(Set(hosts)) }
    }

    /// For a reader that is still open: a profile may have arrived since.
    public func checkAllowed() throws { try checkAllowed(by: .app) }

    func checkAllowed(by opener: DatabaseOpening.Opener) throws {
        let settings = CompanySettings.current
        if opener != .app, settings.areDatabaseCommandsOff { throw CompanyRefusal.databaseCommands }
        guard allowed(by: settings) else { throw CompanyRefusal.database(description) }
    }
}
