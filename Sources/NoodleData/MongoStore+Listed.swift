import DNSClient
import MongoClient
import MongoCore
import NIOPosix

/// MongoDB while a company lists the databases that may be opened.
extension MongoStore {
    /// The first server that is allowed and answers.
    func listed(_ settings: ConnectionSettings) async throws -> (connection: MongoConnection, host: String) {
        var hosts = settings.hosts
        if settings.isSRV { hosts = try await freely { [name = address.host] in try await Self.members(of: name) } }
        var problem: any Error = DataRefusal(String(localized: "There is no MongoDB cluster named \(address.host)."))
        for host in try Self.allowed(hosts, onward) {
            var one = ConnectionSettings(authentication: settings.authentication, authenticationSource: settings.authenticationSource, hosts: [host], targetDatabase: settings.targetDatabase,
                                         useSSL: address.encryption != .off, connectTimeout: settings.connectTimeout, socketTimeout: settings.socketTimeout, applicationName: settings.applicationName)
            one.sslCaCertificatePath = settings.sslCaCertificatePath
            do { return (try await direct(one), host.hostname) } catch { problem = error }
            try Task.checkCancellation()
        }
        throw problem
    }

    /// Fails only when none is allowed.
    static func allowed(_ hosts: [ConnectionSettings.Host], _ onward: Onward) throws -> [ConnectionSettings.Host] {
        var refusal: (any Error)?
        let found = hosts.filter { host in do { try onward(host.hostname); return true } catch { refusal = refusal ?? error; return false } }
        if found.isEmpty, let refusal { throw refusal }
        return found
    }

    /// The servers DNS lists for the name of a cluster.
    private static func members(of name: String) async throws -> [ConnectionSettings.Host] {
        let client = try await DNSClient.connect(on: MultiThreadedEventLoopGroup.singleton).get()
        // Also keeps it until the answer is here: it drops its questions when it goes.
        defer { _ = client.close() }
        return try await client.getSRVRecords(from: "_mongodb._tcp." + name).get().map { .init(hostname: $0.resource.domainName.string, port: Int($0.resource.port)) }
    }
}
