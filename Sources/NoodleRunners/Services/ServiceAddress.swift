import Foundation

public struct ServiceProblem: LocalizedError, Equatable, Sendable {
    public let errorDescription: String?
    /// Signing in, or signing in again, is what helps.
    public let needsSignIn: Bool
    /// The service knows this sign-in and refuses it. Asked again and again, it may lock the person out.
    public let isFinal: Bool
    public init(_ text: String, needsSignIn: Bool = false, isFinal: Bool? = nil) { errorDescription = text; self.needsSignIn = needsSignIn; self.isFinal = isFinal ?? needsSignIn }
}

public enum BuildResult: Sendable { case waiting, running, passed, unstable, failed, stopped, unknown }

/// The address of a service a team already runs.
enum ServiceAddress {
    /// A token goes out unprotected only to this Mac or the network it is on.
    static func url(_ address: String, name: String, example: String) throws(ServiceProblem) -> URL {
        let wrong = ServiceProblem(String(localized: "That is not a web address. It looks like \(example)."))
        let typed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URLComponents(string: typed.contains("://") ? typed : "http://" + typed)?.host, !host.isEmpty,
              // Without a scheme, a server elsewhere is asked over https, and one nearby over http.
              var parts = URLComponents(string: typed.contains("://") ? typed : (isNearby(host) ? "http://" : "https://") + typed),
              ["http", "https"].contains(parts.scheme?.lowercased()) else { throw wrong }
        guard parts.user == nil, parts.password == nil else { throw ServiceProblem(String(localized: "Put the name and the token in their own fields, not in the address.")) }
        guard parts.scheme?.lowercased() == "https" || isNearby(host) else {
            throw ServiceProblem(String(localized: "\(host) is outside this Mac's own network, so \(name) needs an address that starts with https. Without it, others could read your token on the way. Whoever runs \(name) can tell you that address."))
        }
        (parts.query, parts.fragment) = (nil, nil)
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.url else { throw wrong }
        return url
    }

    static func isNearby(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: ["[", "]"])
        if name == "localhost" || name == "::1" || name.hasSuffix(".local") || name.hasSuffix(".localhost") { return true }
        let numbers = name.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        // 134744072 and 0x8080808 are ways to write 8.8.8.8.
        if name.first?.isNumber == true, !name.contains(".") { return false }
        guard numbers.count == 4, name.split(separator: ".", omittingEmptySubsequences: false).count == 4 else { return !name.contains(".") && !name.contains(":") }
        return numbers[0] == 127 || numbers[0] == 10 || numbers[0] == 192 && numbers[1] == 168 || numbers[0] == 172 && (16...31).contains(numbers[1])
    }
}
