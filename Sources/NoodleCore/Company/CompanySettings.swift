import Foundation

/// What a company decides for its Macs, from a management profile (ADR 0050). Only values macOS says are forced count,
/// so a person cannot set or undo one with `defaults`. A value of the wrong kind counts as the strict choice.
public struct CompanySettings: Sendable, Equatable {
    /// The preference domain a profile sets, for the app, `noodle`, `noodled` and `noodle-database` alike.
    public static let domain = "dev.getnoodle.Noodle"

    public enum Key: String, Sendable, CaseIterable {
        case cloudAI = "DisableCloudAI"
        case databaseCommands = "DisableDatabaseCommands"
        case allowedDatabases = "AllowedDatabases"
        case publicLinks = "DisablePublicLinks"
        case localPorts = "KeepPortsOnThisMac"
        case updates = "DisableUpdates"
    }

    public var isCloudAIOff = false
    public var areDatabaseCommandsOff = false
    /// Hosts, `*.example.com` for everything under a name, and `files` for SQLite files. nil allows all.
    public var allowedDatabases: [String]?
    public var arePublicLinksOff = false
    public var arePortsLocal = false
    public var areUpdatesOff = false

    public init() {}

    /// `forced` answers with the value a profile forces, or nil.
    public init(forced: (Key) -> Any?) {
        func isOn(_ key: Key) -> Bool {
            guard let value = forced(key) else { return false }
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return true }
            return number.boolValue
        }
        isCloudAIOff = isOn(.cloudAI)
        areDatabaseCommandsOff = isOn(.databaseCommands)
        allowedDatabases = forced(.allowedDatabases).map { ($0 as? [Any])?.compactMap { ($0 as? String).map(Self.plain) } ?? [] }
        arePublicLinksOff = isOn(.publicLinks)
        arePortsLocal = isOn(.localPorts)
        areUpdatesOff = isOn(.updates)
    }

    /// Tests decide for themselves. Nothing outside the process can set it.
    @TaskLocal static var testing: CompanySettings?

    /// As they are now: a profile can arrive while Noodle runs.
    public static var current: CompanySettings {
        if let testing { return testing }
        #if DEBUG
        // A property list in place of a profile, which only device management can install. Release builds ignore it.
        if let path = ProcessInfo.processInfo.environment["NOODLE_COMPANY_SETTINGS"] {
            let values = NSDictionary(contentsOfFile: path)
            return CompanySettings { values?[$0.rawValue] }
        }
        #endif
        let domain = domain as CFString
        CFPreferencesAppSynchronize(domain)
        return CompanySettings { key in
            let name = key.rawValue as CFString
            return CFPreferencesAppValueIsForced(name, domain) ? CFPreferencesCopyAppValue(name, domain) : nil
        }
    }

    public var isManaged: Bool { self != CompanySettings() }

    /// One short phrase for each thing the company decided.
    public var summary: [String] {
        var parts: [String] = []
        if isCloudAIOff { parts.append("cloud AI off") }
        if areDatabaseCommandsOff { parts.append("databases off for commands and agents") }
        if let allowedDatabases { parts.append(allowedDatabases.isEmpty ? "no databases" : "databases only on " + allowedDatabases.joined(separator: " ")) }
        if arePublicLinksOff { parts.append("public links off") }
        if arePortsLocal { parts.append("ports on this Mac only") }
        if areUpdatesOff { parts.append("updates by the company") }
        return parts
    }

    // MARK: Databases

    public static let files = "files"

    /// Whether a database may be opened: every one of its hosts, or `files` for a SQLite file.
    public func allows(databaseHosts hosts: [String]) -> Bool {
        guard let allowedDatabases else { return true }
        return !hosts.isEmpty && hosts.map(Self.plain).allSatisfy { host in
            allowedDatabases.contains { rule in rule.hasPrefix("*.") ? host.hasSuffix(rule.dropFirst()) && host.count > rule.count - 1 : host == rule }
        }
    }

    /// The reserved entry for local files is never a DNS name, including after a redirect.
    public func allowsNetworkDatabases(_ hosts: [String]) -> Bool {
        guard allowedDatabases != nil else { return true }
        return !hosts.contains { Self.plain($0) == Self.files } && allows(databaseHosts: hosts)
    }

    private static func plain(_ host: String) -> String {
        var host = host.trimmingCharacters(in: .whitespaces).lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        return host
    }

    // MARK: Ports

    /// The address a published port may listen on. Every address of the Mac becomes this Mac only; one of its network addresses is refused.
    public func portAddress(_ asked: String) throws -> String {
        guard arePortsLocal else { return asked }
        switch asked {
        case "", "0.0.0.0": return "127.0.0.1"
        case "::", "[::]": return "::1"
        default:
            guard asked == "::1" || asked == "localhost" || Self.isLoopback(asked) else { throw CompanyRefusal.ports(asked) }
            return asked
        }
    }

    private static func isLoopback(_ address: String) -> Bool {
        var parsed = in_addr()
        return inet_pton(AF_INET, address, &parsed) == 1 && UInt32(bigEndian: parsed.s_addr) >> 24 == 127
    }
}

/// Why something a company turned off did not happen.
public enum CompanyRefusal: Error, LocalizedError, Equatable, CustomStringConvertible {
    case cloudAI, databaseCommands, database(String), publicLinks, ports(String), modelSharing, updates

    public var errorDescription: String? {
        switch self {
        case .cloudAI: "Your company has turned off cloud AI in Noodle. Models on this Mac still work."
        case .databaseCommands: "Your company has turned off databases for commands and agents."
        case .database(let name): "Your company does not allow \(name) in Noodle."
        case .publicLinks: "Your company has turned off public links."
        case .ports(let address): "Your company keeps ports on this Mac, so \(address) cannot be used. Publish on 127.0.0.1."
        case .modelSharing: "Your company keeps ports on this Mac, so models cannot be shared with other devices."
        case .updates: "Your company manages Noodle's updates."
        }
    }
    public var description: String { errorDescription ?? "" }
}
