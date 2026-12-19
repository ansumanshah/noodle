import Foundation

/// The authority behind the model server's HTTPS address on the LAN. It is separate from the localhost and noodle.local
/// ones (own folder `tls/model-lan`; the certificate names are in the SAN and the name constraint, the CNs are fixed because a CN is limited to 64 characters) and name-constrained to this Mac's exact `<name>.local` plus private IPv4 ranges, so
/// trusting it on another device lets nobody vouch for any other site. Trust is never changed here: the user installs the file.
public struct ModelLANCA: Sendable {
    public let host: String
    public let directory: URL
    public var certificate: URL { directory.appendingPathComponent("ca.pem") }
    var key: URL { directory.appendingPathComponent("ca.key") }
    private var hostFile: URL { directory.appendingPathComponent("host") }
    private var leafDirectory: URL { directory.appendingPathComponent("leaf", isDirectory: true) }
    public var leafCertificate: URL { leafDirectory.appendingPathComponent("leaf.pem") }
    private var namesFile: URL { leafDirectory.appendingPathComponent("names") }
    private static let thirtyDays = "2592000", sixtyDays = "5184000"
    /// Present from the moment a replacement authority is installed until the user has been told (survives a crash in between).
    private var noticeFile: URL { directory.appendingPathComponent("new-authority") }

    public init(root: URL, host: String) {
        self.host = host
        directory = root.appendingPathComponent("tls", isDirectory: true).appendingPathComponent("model-lan", isDirectory: true)
    }

    /// `<one label>.local`, lowercase letters, digits and hyphens: safe in a certificate and a file.
    public static func isSupportedHost(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 2, labels[1] == "local", let name = labels.first?.utf8, (1...63).contains(name.count),
              name.first != 45, name.last != 45 else { return false }
        return name.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    /// Canonical dotted IPv4 in 10/8, 172.16/12 or 192.168/16.
    public static func isPrivateIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard parts.count == 4, parts.map(String.init).joined(separator: ".") == text else { return false }
        return parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168)
    }

    static func authorityConfig(host: String) -> String {
        """
        [req]
        distinguished_name=dn
        prompt=no
        x509_extensions=ext
        [dn]
        CN=Noodle Model Network Authority
        O=Noodle
        [ext]
        basicConstraints=critical,CA:TRUE,pathlen:0
        keyUsage=critical,keyCertSign,cRLSign
        nameConstraints=critical,permitted;DNS:\(host),permitted;IP:10.0.0.0/255.0.0.0,permitted;IP:172.16.0.0/255.240.0.0,permitted;IP:192.168.0.0/255.255.0.0,excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0
        subjectKeyIdentifier=hash
        """
    }

    static func leafConfig(names: [String]) -> String {
        let alt = names.enumerated().map { "\(isPrivateIPv4($0.element) ? "IP" : "DNS").\($0.offset + 1)=\($0.element)" }.joined(separator: "\n")
        return """
        [req]
        distinguished_name=dn
        prompt=no
        [dn]
        CN=Noodle Model Network Server
        [ext]
        basicConstraints=critical,CA:FALSE
        keyUsage=critical,digitalSignature,keyEncipherment
        extendedKeyUsage=serverAuth
        authorityKeyIdentifier=keyid
        subjectAltName=@alt
        [alt]
        \(alt)
        """
    }

    private enum Freshness { case fresh, expired, unknown }

    /// `expired` only when openssl ran and said so (exit 1); a tool that could not run is `unknown`, never a reason to delete.
    private static func freshness(of file: URL, seconds: String) -> Freshness {
        guard let (status, _) = try? runCapturing(URL(fileURLWithPath: LocalCA.openssl), ["x509", "-checkend", seconds, "-noout", "-in", file.path])
        else { return .unknown }
        return status == 0 ? .fresh : status == 1 ? .expired : .unknown
    }

    /// PKCS#12 (see `LocalCA.bundlePassphrase`) for this Mac's name and, when given, its current private IPv4. Creates the
    /// authority if missing and replaces it when the Mac's name changed or it expires within 30 days. A replacement is built
    /// complete in a private folder and swapped in, so a failed run leaves the old files (or none) and the next run can retry.
    /// `newAuthority` stays true until `noticeShown()`: devices must trust the new file. The leaf is reissued when the names
    /// differ or it expires within 60 days. Blocking: runs openssl.
    public func identityBundle(ip: String?) throws -> (bundle: Data, newAuthority: Bool) {
        guard Self.isSupportedHost(host) else { throw LocalCA.Failure.tool("\(host) is not a usable .local name") }
        if let ip, !Self.isPrivateIPv4(ip) { throw LocalCA.Failure.tool("\(ip) is not a private IPv4 address") }
        let fm = FileManager.default
        let names = [host] + (ip.map { [$0] } ?? [])
        let had = fm.fileExists(atPath: certificate.path)
        if !had, fm.fileExists(atPath: key.path) {
            throw LocalCA.Failure.tool("CA certificate is missing but its key exists at \(key.path); refusing to replace the key")
        }
        let replace = had && ((try? String(contentsOf: hostFile, encoding: .utf8)) != host || Self.freshness(of: certificate, seconds: Self.thirtyDays) == .expired)
        if replace || !had {
            let parent = directory.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let work = parent.appendingPathComponent("model-lan-new-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: work) }
            try makeAuthority(in: work)
            try makeLeaf(authority: work, into: work.appendingPathComponent("leaf", isDirectory: true), names: names)
            if replace { try Data().write(to: work.appendingPathComponent("new-authority")) }
            if had { _ = try fm.replaceItemAt(directory, withItemAt: work) } else {
                try? fm.removeItem(at: directory)  // leftovers of a run that never produced a certificate or key
                try fm.moveItem(at: work, to: directory)
            }
        } else if (try? String(contentsOf: namesFile, encoding: .utf8)) != names.joined(separator: ",")
                    || Self.freshness(of: leafCertificate, seconds: Self.sixtyDays) == .expired {
            let work = directory.appendingPathComponent("leaf-new-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: work) }
            try makeLeaf(authority: directory, into: work, names: names)
            if fm.fileExists(atPath: leafDirectory.path) { _ = try fm.replaceItemAt(leafDirectory, withItemAt: work) } else { try fm.moveItem(at: work, to: leafDirectory) }
        }
        return (try Data(contentsOf: leafDirectory.appendingPathComponent("identity.p12")), fm.fileExists(atPath: noticeFile.path))
    }

    /// Call once the user has been told to trust the new authority file.
    public func noticeShown() { try? FileManager.default.removeItem(at: noticeFile) }

    private func makeAuthority(in dir: URL) throws {
        let cnf = dir.appendingPathComponent("ca.cnf"), key = dir.appendingPathComponent("ca.key")
        defer { try? FileManager.default.removeItem(at: cnf) }
        try Self.authorityConfig(host: host).write(to: cnf, atomically: true, encoding: .utf8)
        try LocalCA.run([LocalCA.openssl, "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-pkeyopt", "ec_param_enc:named_curve",
                         "-nodes", "-sha256", "-days", "825", "-config", cnf.path, "-keyout", key.path, "-out", dir.appendingPathComponent("ca.pem").path])
        chmod(key.path, 0o600)
        try host.write(to: dir.appendingPathComponent("host"), atomically: true, encoding: .utf8)
    }

    private func makeLeaf(authority: URL, into leafDir: URL, names: [String]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: leafDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let leaf = leafDir.appendingPathComponent("leaf.pem"), bundle = leafDir.appendingPathComponent("identity.p12")
        let cnf = leafDir.appendingPathComponent("leaf.cnf"), csr = leafDir.appendingPathComponent("leaf.csr")
        let leafKey = leafDir.appendingPathComponent("leaf.key")
        defer { for file in [cnf, csr, leafKey] { try? fm.removeItem(at: file) } }
        try Self.leafConfig(names: names).write(to: cnf, atomically: true, encoding: .utf8)
        // RSA, not EC: macOS cannot import an EC key from an in-memory PKCS#12 bundle.
        try LocalCA.run([LocalCA.openssl, "req", "-new", "-newkey", "rsa:2048", "-nodes", "-config", cnf.path, "-keyout", leafKey.path, "-out", csr.path])
        chmod(leafKey.path, 0o600)
        let ca = authority.appendingPathComponent("ca.pem")
        try LocalCA.run([LocalCA.openssl, "x509", "-req", "-in", csr.path, "-CA", ca.path, "-CAkey", authority.appendingPathComponent("ca.key").path,
                         "-CAcreateserial", "-CAserial", authority.appendingPathComponent("ca.srl").path, "-sha256", "-days", "90", "-extfile", cnf.path,
                         "-extensions", "ext", "-out", leaf.path])
        try LocalCA.run([LocalCA.openssl, "pkcs12", "-export", "-inkey", leafKey.path, "-in", leaf.path, "-certfile", ca.path,
                         "-passout", "pass:\(LocalCA.bundlePassphrase)", "-out", bundle.path])
        chmod(bundle.path, 0o600)
        try names.joined(separator: ",").write(to: leafDir.appendingPathComponent("names"), atomically: true, encoding: .utf8)
    }

    /// True when openssl accepts `leaf` as issued by this authority.
    public func verifies(_ leaf: URL) -> Bool {
        (try? LocalCA.run([LocalCA.openssl, "verify", "-CAfile", certificate.path, leaf.path])) != nil
    }
}
