import Foundation

/// Addresses that are not quite URLs: MongoDB names several servers in one, and an AWS secret holds slashes nobody escapes.
extension DataAddress {
    private struct Parts {
        var user = "", password: String?, place = "", path = "", options: [String: String] = [:]

        init(_ text: String) {
            var rest = Substring(text)
            if let start = rest.range(of: "://") { rest = rest[start.upperBound...] }
            // The last @ ends the login: a password may hold one, a host may not.
            if let at = rest.lastIndex(of: "@") {
                let login = rest[..<at], colon = login.firstIndex(of: ":")
                user = Self.plain(login[..<(colon ?? login.endIndex)])
                password = colon.map { Self.plain(login[login.index(after: $0)...]) }
                rest = rest[rest.index(after: at)...]
            }
            if let mark = rest.firstIndex(of: "?") {
                for item in rest[rest.index(after: mark)...].split(separator: "&") {
                    let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    options[pair[0].lowercased()] = pair.count > 1 ? Self.plain(pair[1]) : ""
                }
                rest = rest[..<mark]
            }
            let ends = rest.firstIndex(of: "/") ?? rest.endIndex
            place = String(rest[..<ends])
            path = Self.plain(rest[ends...].dropFirst())
        }
        private static func plain(_ text: Substring) -> String { text.removingPercentEncoding ?? String(text) }
    }

    /// `mongodb://name:password@one:27017,two:27017/database` or `mongodb+srv://name:password@cluster/database`.
    init(mongo text: String, scheme: String) throws {
        let parts = Parts(text), isCluster = scheme == "mongodb+srv"
        var hosts: [String] = []
        for given in parts.place.split(separator: ",") { hosts.append(given.contains(":") || isCluster ? String(given) : "\(given):27017") }
        guard hosts.allSatisfy({ Self.host($0) != nil }), let first = hosts.first, let host = Self.host(first) else { throw DataRefusal(String(localized: "The address needs a user name and a host, as in \(scheme)://name:password@host/database.")) }
        var options = parts.options
        // What the servers of a cluster say in DNS, and what a person's address leaves out.
        if isCluster, options["authsource"] == nil { options["authsource"] = "admin" }
        if isCluster { options["srv"] = "true" }
        let file = options["tlscafile"].flatMap { $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath }
        if let file, !FileManager.default.isReadableFile(atPath: file) { throw DataRefusal(String(localized: "There is no certificate file at \(file).")) }
        let isLocal = !isCluster && hosts.allSatisfy { Self.host($0).map { Self.isLocal($0.name) } ?? false }
        let asked = options["tls"] ?? options["ssl"], isLoose = [options["tlsinsecure"], options["tlsallowinvalidcertificates"]].contains("true")
        if isLoose { throw DataRefusal(String(localized: "Noodle always checks the certificate of a MongoDB server. Use tlsCAFile=/path/to/file.pem in place of tlsInsecure.")) }
        let encryption: Encryption = if asked == "false" { .off } else if asked == "true" || file != nil || !isLocal { .verified } else { .off }
        guard encryption != .off || isLocal else { throw DataRefusal(String(localized: "tls=false would send the password and your data unprotected over the network. Remove it from the address.")) }
        self.init(kind: .mongodb, text: text, host: host.name, port: host.port ?? 27017, user: parts.user, password: parts.password, database: parts.path, encryption: encryption,
                  certificateFile: file, hosts: hosts, options: options)
    }

    /// `dynamodb://ACCESS_KEY:SECRET@eu-west-1`, or a host and port for DynamoDB Local.
    init(dynamo text: String) throws {
        let parts = Parts(text), usage = String(localized: "Write it as dynamodb://ACCESS_KEY_ID:SECRET_ACCESS_KEY@region, for example @eu-west-1.")
        guard !parts.user.isEmpty, let secret = parts.password, !secret.isEmpty, let place = Self.host(parts.place) else { throw DataRefusal(usage) }
        var options = parts.options
        if Self.isLocal(place.name) {
            options["region"] = options["region"] ?? "us-east-1"
            self.init(kind: .dynamodb, text: text, host: place.name, port: place.port ?? 8000, user: parts.user, password: secret, database: "", encryption: .off, options: options)
            return
        }
        guard place.port == nil, place.name.wholeMatch(of: /[a-z]{2}(-[a-z]+)+-\d/) != nil else { throw DataRefusal(usage) }
        options["region"] = place.name
        let host = "dynamodb.\(place.name).amazonaws.com" + (place.name.hasPrefix("cn-") ? ".cn" : "")
        self.init(kind: .dynamodb, text: text, host: host, port: 443, user: parts.user, password: secret, database: "", encryption: .verified, options: options)
    }

    /// `redis://name:password@host:6379/0`, or `rediss://` when it is encrypted. Most servers have a password and no name.
    init(redis text: String, isEncrypted: Bool) throws {
        let parts = Parts(text), options = parts.options
        guard let place = Self.host(parts.place), parts.path.isEmpty || Int(parts.path) != nil else { throw DataRefusal(String(localized: "Write it as redis://:password@host:6379, or rediss:// when the server is encrypted.")) }
        let file = (options["sslrootcert"] ?? options["ssl_ca_certs"]).flatMap { $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath }
        if let file, !FileManager.default.isReadableFile(atPath: file) { throw DataRefusal(String(localized: "There is no certificate file at \(file).")) }
        guard isEncrypted || Self.isLocal(place.name) else {
            throw DataRefusal(String(localized: "redis:// would send the password and your data unprotected over the network. Write rediss:// if the server is encrypted, or connect through an SSH tunnel to this Mac."))
        }
        let isLoose = file == nil && (options["sslmode"] == "require" || options["ssl_cert_reqs"] == "none")
        self.init(kind: .redis, text: text, host: place.name, port: place.port ?? 6379, user: parts.user, password: parts.password.flatMap { $0.isEmpty ? nil : $0 }, database: parts.path.isEmpty ? "0" : parts.path,
                  encryption: !isEncrypted ? .off : isLoose ? .unverified : .verified, certificateFile: file, options: options)
    }

    /// `s3://ACCESS_KEY:SECRET@eu-west-1/bucket` at AWS, or a host for MinIO, R2 and others. Without a bucket all of them are listed.
    init(bucket text: String) throws {
        let parts = Parts(text), usage = String(localized: "Write it as s3://ACCESS_KEY_ID:SECRET_ACCESS_KEY@region/bucket, or with your server's host in place of the region.")
        guard !parts.user.isEmpty, let secret = parts.password, !secret.isEmpty, let place = Self.host(parts.place) else { throw DataRefusal(usage) }
        var options = parts.options
        let bucket = parts.path.split(separator: "/").first.map(String.init) ?? "", isLocal = Self.isLocal(place.name)
        guard isLocal || place.name.contains(".") else {
            guard place.port == nil, place.name.wholeMatch(of: /[a-z]{2}(-[a-z]+)+-\d/) != nil else { throw DataRefusal(usage) }
            options["region"] = place.name
            self.init(kind: .s3, text: text, host: "s3.\(place.name).amazonaws.com" + (place.name.hasPrefix("cn-") ? ".cn" : ""), port: 443, user: parts.user, password: secret, database: bucket, encryption: .verified, options: options)
            return
        }
        if place.name.hasSuffix(".r2.cloudflarestorage.com") { options["region"] = options["region"] ?? "auto" }
        let isEncrypted = !isLocal || options["tls"] == "true"
        self.init(kind: .s3, text: text, host: place.name, port: place.port ?? (isEncrypted ? 443 : 9000), user: parts.user, password: secret, database: bucket, encryption: isEncrypted ? .verified : .off, options: options)
    }

    /// `rabbitmq://name:password@host:15672`. An app's own `amqp://` address works too: the management page is on another port of the same server.
    init(rabbit text: String, isEncrypted: Bool) throws {
        let parts = Parts(text)
        guard !parts.user.isEmpty, let place = Self.host(parts.place) else { throw DataRefusal(String(localized: "The address needs a user name and a host, as in rabbitmq://name:password@host.")) }
        let isLocal = Self.isLocal(place.name), given = [5671, 5672].contains(place.port) ? nil : place.port
        self.init(kind: .rabbitmq, text: text, host: place.name, port: given ?? (isLocal ? 15672 : 443), user: parts.user, password: parts.password, database: "", encryption: isLocal && !isEncrypted ? .off : .verified, options: parts.options)
    }

    /// `host`, `host:27017` or `[::1]:27017`.
    static func host(_ text: String) -> (name: String, port: Int?)? {
        guard let found = text.wholeMatch(of: /(?:\[([0-9a-fA-F:.]+)\]|([^:\[\]\/\s]+))(?::(\d{1,5}))?/), let name = found.output.1 ?? found.output.2 else { return nil }
        let port = found.output.3.flatMap { Int($0) }
        if let port, !(1...65535).contains(port) { return nil }
        return (String(name), port)
    }
}
