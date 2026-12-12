import CommonCrypto
import CryptoKit
import Foundation

/// Salted PBKDF2-HMAC-SHA256. Only this record is kept for a link's password, in memory.
struct PasswordHash: Sendable {
    static let defaultRounds = 210_000
    let salt: Data, rounds: Int, hash: Data

    init(password: String, rounds: Int = defaultRounds) {
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) }) // the system generator
        self.salt = salt; self.rounds = rounds
        hash = Self.derive(password, salt: salt, rounds: rounds)
    }

    private static func derive(_ password: String, salt: Data, rounds: Int) -> Data {
        var out = Data(count: 32)
        let pw = Array(password.utf8)
        _ = out.withUnsafeMutableBytes { o in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { CChar(bitPattern: $0) }, pw.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
                                     o.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        return out
    }

    func verify(_ password: String) -> Bool {
        Self.constantTimeEqual(Self.derive(password, salt: salt, rounds: rounds), hash)
    }

    static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }
}

/// Session cookie value `<expiry unix seconds>.<hex HMAC-SHA256 of the expiry>`, keyed per link.
struct SessionSigner: Sendable {
    let key: SymmetricKey
    init(key: SymmetricKey = SymmetricKey(size: .bits256)) { self.key = key }

    private func mac(_ text: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key)) }

    func issue(now: Date, lifetime: TimeInterval) -> String {
        let expiry = String(Int(now.timeIntervalSince1970 + lifetime))
        return expiry + "." + mac(expiry).map { String(format: "%02x", $0) }.joined()
    }

    func isValid(_ token: String, now: Date) -> Bool {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let expiry = Int(parts[0]), let given = Self.unhex(String(parts[1])) else { return false }
        let good = PasswordHash.constantTimeEqual(given, mac(String(parts[0])))
        return good && Double(expiry) > now.timeIntervalSince1970
    }

    private static func unhex(_ s: String) -> Data? {
        guard s.count % 2 == 0 else { return nil }
        var out = Data(), i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            out.append(b); i = j
        }
        return out
    }
}

/// Failed-login counter with exponential lockout. The first `free` failures cost nothing, then the key is locked for
/// `base` seconds, doubling per extra failure up to `cap`. Remembers at most `maxKeys` keys.
final class LoginLimiter: @unchecked Sendable {
    private struct Record { var failures = 0, lockedUntil = Date.distantPast, last = Date.distantPast }
    private let lock = NSLock()
    private var records: [String: Record] = [:]
    let free: Int, base: TimeInterval, cap: TimeInterval, maxKeys: Int

    init(free: Int = 5, base: TimeInterval = 30, cap: TimeInterval = 900, maxKeys: Int = 1024) {
        self.free = free; self.base = base; self.cap = cap; self.maxKeys = maxKeys
    }

    /// Seconds to wait, or nil when an attempt is allowed.
    func retryAfter(_ key: String, now: Date) -> TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        guard let r = records[key], r.lockedUntil > now else { return nil }
        return r.lockedUntil.timeIntervalSince(now)
    }

    func recordFailure(_ key: String, now: Date) {
        lock.lock(); defer { lock.unlock() }
        var r = records[key] ?? Record()
        // A quiet key forgets its past, so an honest typo made yesterday does not count.
        if now.timeIntervalSince(r.last) > cap * 2 { r = Record() }
        r.failures += 1; r.last = now
        if r.failures > free { r.lockedUntil = now.addingTimeInterval(min(cap, base * pow(2, Double(min(r.failures - free - 1, 20))))) }
        if records[key] == nil, records.count >= maxKeys,
           let oldest = records.min(by: { $0.value.last < $1.value.last })?.key { records[oldest] = nil }
        records[key] = r
    }

    func recordSuccess(_ key: String) { lock.lock(); records[key] = nil; lock.unlock() }
}

struct LinkRequest {
    var method: String
    var target: String
    var headers: [(name: String, value: String)]
    var body = Data()
    func header(_ name: String) -> String? { headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value }
}

enum LinkDecision {
    case respond(status: Int, headers: [(String, String)], body: Data)
    /// Forward the request with these headers (the session cookie removed).
    case pass(headers: [(name: String, value: String)])
}

/// Everything the proxy decides about one request, with no I/O so it can be tested directly.
final class LinkAuthGate: @unchecked Sendable {
    static let cookieName = "noodle_link_session"
    static let loginPath = "/__noodle_login"
    static let sessionLifetime: TimeInterval = 86_400
    private let password: PasswordHash
    private let signer: SessionSigner
    private let perIP: LoginLimiter
    private let global: LoginLimiter

    init(password: PasswordHash, signer: SessionSigner = SessionSigner(), perIP: LoginLimiter = LoginLimiter(),
         global: LoginLimiter = LoginLimiter(free: 50, base: 30, cap: 900, maxKeys: 1)) {
        self.password = password; self.signer = signer; self.perIP = perIP; self.global = global
    }

    /// Blocks for one PBKDF2 run on a login attempt: call it off the proxy queue.
    func decide(_ request: LinkRequest, now: Date = Date()) -> LinkDecision {
        let ip = request.header("CF-Connecting-IP").map { String($0.prefix(64)) } ?? "local"
        let path = String(request.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        if path == Self.loginPath, request.method == "POST" { return login(request, ip: ip, now: now) }
        let cookies = (request.header("Cookie") ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let prefix = Self.cookieName + "="
        let session = cookies.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        if let session, signer.isValid(session, now: now) {
            let kept = cookies.filter { !$0.hasPrefix(prefix) }.joined(separator: "; ")
            var headers = request.headers.filter { $0.name.caseInsensitiveCompare("Cookie") != .orderedSame }
            if !kept.isEmpty { headers.append((name: "Cookie", value: kept)) }
            return .pass(headers: headers)
        }
        return page(status: 401, next: request.target, message: nil)
    }

    private func login(_ request: LinkRequest, ip: String, now: Date) -> LinkDecision {
        if let wait = perIP.retryAfter(ip, now: now) ?? global.retryAfter("*", now: now) { return tooMany(wait) }
        var form: [String: String] = [:]
        for pair in String(decoding: request.body, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2 else { continue }
            func decode(_ s: Substring) -> String { s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" }
            form[decode(kv[0])] = decode(kv[1])
        }
        let next = Self.safeNext(form["next"])
        guard let given = form["password"], password.verify(given) else {
            perIP.recordFailure(ip, now: now); global.recordFailure("*", now: now)
            if let wait = perIP.retryAfter(ip, now: now) ?? global.retryAfter("*", now: now) { return tooMany(wait) }
            return page(status: 401, next: next, message: "Wrong password.")
        }
        perIP.recordSuccess(ip)
        let cookie = "\(Self.cookieName)=\(signer.issue(now: now, lifetime: Self.sessionLifetime)); Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=\(Int(Self.sessionLifetime))"
        return .respond(status: 303, headers: [("Location", next), ("Set-Cookie", cookie), ("Cache-Control", "no-store")], body: Data())
    }

    /// Only a same-site absolute path: never `//host` or a scheme, so the redirect cannot leave the link.
    static func safeNext(_ raw: String?) -> String {
        guard let raw, raw.hasPrefix("/"), !raw.hasPrefix("//"), !raw.hasPrefix("/\\"), raw.count < 2048,
              !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }), !raw.hasPrefix(loginPath) else { return "/" }
        return raw
    }

    private func tooMany(_ wait: TimeInterval) -> LinkDecision {
        let seconds = max(1, Int(wait.rounded(.up)))
        return page(status: 429, next: "/", message: "Too many attempts. Try again in \(seconds) seconds.", extra: [("Retry-After", String(seconds))])
    }

    private func page(status: Int, next: String, message: String?, extra: [(String, String)] = []) -> LinkDecision {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let note = message.map { "<p class=\"note\">\(esc($0))</p>" } ?? ""
        let html = """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Password required</title><style>
        :root{color-scheme:light dark}body{font:16px system-ui,sans-serif;display:grid;place-items:center;min-height:100vh;margin:0}
        form{width:min(22rem,90vw);display:grid;gap:.75rem}h1{font-size:1.2rem;margin:0}
        input,button{font:inherit;padding:.6rem .75rem;border-radius:.5rem;border:1px solid #8886}
        button{background:#2563eb;color:#fff;border-color:#2563eb;cursor:pointer}.note{margin:0;color:#dc2626}
        </style></head><body><form method="post" action="\(Self.loginPath)"><h1>This link is password protected</h1>\(note)
        <input type="password" name="password" placeholder="Password" autocomplete="current-password" autofocus required>
        <input type="hidden" name="next" value="\(esc(Self.safeNext(next)))"><button type="submit">Continue</button></form></body></html>
        """
        let csp = "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'"
        return .respond(status: status, headers: [("Content-Type", "text/html; charset=utf-8"), ("Cache-Control", "no-store"),
                                                  ("Content-Security-Policy", csp), ("X-Frame-Options", "DENY"),
                                                  ("X-Content-Type-Options", "nosniff")] + extra, body: Data(html.utf8))
    }
}
