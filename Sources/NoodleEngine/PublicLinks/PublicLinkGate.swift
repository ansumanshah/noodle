import CryptoKit
import Foundation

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
    /// SHA-256 of the user name for `--auth user:pass`; nil when any user name (or none) is accepted.
    private let user: Data?
    private let signer: SessionSigner
    private let perIP: LoginLimiter
    private let global: LoginLimiter
    private let lock = NSLock()
    /// Every check runs here, one at a time: each attempt sees the failures recorded before it, and the slow hash
    /// never uses more than one core however many guesses arrive at once.
    private let checks = DispatchQueue(label: "app.noodle.link-auth", qos: .userInitiated)
    /// HMAC of the last `Authorization` value that verified, so a script sending Basic credentials pays PBKDF2 once.
    private var verifiedBasic: Data?

    init(password: PasswordHash, user: String? = nil, signer: SessionSigner = SessionSigner(), perIP: LoginLimiter = LoginLimiter(),
         global: LoginLimiter = LoginLimiter(free: 50, base: 30, cap: 900, maxKeys: 1)) {
        self.password = password; self.signer = signer; self.perIP = perIP; self.global = global
        self.user = user.map { Data(SHA256.hash(data: Data($0.utf8))) }
    }

    private func userMatches(_ given: String?) -> Bool {
        guard let user else { return true }
        return PasswordHash.constantTimeEqual(Data(SHA256.hash(data: Data((given ?? "").utf8))), user)
    }

    /// Decides on the gate's serial queue and hands the answer to `done` there. The proxy uses only this.
    func check(_ request: LinkRequest, _ done: @escaping @Sendable (LinkDecision) -> Void) {
        checks.async { done(self.decide(request)) }
    }

    /// Always runs PBKDF2, so a wrong user name takes as long as a wrong password.
    private func check(_ name: String?, _ given: String) -> Bool {
        let userOK = userMatches(name), passwordOK = password.verify(given)
        return userOK && passwordOK
    }

    /// Blocks for one PBKDF2 run on a login attempt: call it off the proxy queue.
    func decide(_ request: LinkRequest, now: Date = Date()) -> LinkDecision {
        let ip = request.header("CF-Connecting-IP").map { String($0.prefix(64)) } ?? "local"
        let path = String(request.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        if path == Self.loginPath, request.method == "POST" { return login(request, ip: ip, now: now) }
        let cookies = request.headers.filter { $0.name.caseInsensitiveCompare("Cookie") == .orderedSame }.map(\.value).joined(separator: ";").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let prefix = Self.cookieName + "="
        let session = cookies.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        if let session, signer.isValid(session, now: now) {
            let kept = cookies.filter { !$0.hasPrefix(prefix) }.joined(separator: "; ")
            var headers = request.headers.filter { $0.name.caseInsensitiveCompare("Cookie") != .orderedSame }
            if !kept.isEmpty { headers.append((name: "Cookie", value: kept)) }
            return .pass(headers: headers)
        }
        // A valid session wins, so a service behind the link can still use its own Basic auth.
        if let auth = request.header("Authorization"), auth.lowercased().hasPrefix("basic ") { return basic(request, auth, ip: ip, now: now) }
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
        guard let given = form["password"], check(form["username"], given) else {
            perIP.recordFailure(ip, now: now); global.recordFailure("*", now: now)
            if let wait = perIP.retryAfter(ip, now: now) ?? global.retryAfter("*", now: now) { return tooMany(wait) }
            return page(status: 401, next: next, message: "Wrong password.")
        }
        perIP.recordSuccess(ip)
        let cookie = "\(Self.cookieName)=\(signer.issue(now: now, lifetime: Self.sessionLifetime)); Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=\(Int(Self.sessionLifetime))"
        return .respond(status: 303, headers: [("Location", next), ("Set-Cookie", cookie), ("Cache-Control", "no-store")], body: Data())
    }

    /// `curl -u user:pass` for scripts. Checked like the form (same limiter), and the header never reaches the service.
    private func basic(_ request: LinkRequest, _ auth: String, ip: String, now: Date) -> LinkDecision {
        let mac = Data(HMAC<SHA256>.authenticationCode(for: Data(auth.utf8), using: signer.key))
        let cached = lock.withLock { verifiedBasic.map { PasswordHash.constantTimeEqual($0, mac) } ?? false }
        if !cached {
            if let wait = perIP.retryAfter(ip, now: now) ?? global.retryAfter("*", now: now) { return tooMany(wait) }
            let decoded = Data(base64Encoded: String(auth.dropFirst(6)).trimmingCharacters(in: .whitespaces)).map { String(decoding: $0, as: UTF8.self) }
            let pair = decoded?.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard let pair, pair.count == 2, check(String(pair[0]), String(pair[1])) else {
                perIP.recordFailure(ip, now: now); global.recordFailure("*", now: now)
                if let wait = perIP.retryAfter(ip, now: now) ?? global.retryAfter("*", now: now) { return tooMany(wait) }
                return page(status: 401, next: request.target, message: "Wrong password.")
            }
            perIP.recordSuccess(ip)
            lock.withLock { verifiedBasic = mac }
        }
        return .pass(headers: request.headers.filter { $0.name.caseInsensitiveCompare("Authorization") != .orderedSame })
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
        let userField = user == nil ? "" : "<input name=\"username\" placeholder=\"User name\" autocomplete=\"username\" required>"
        let note = message.map { "<p class=\"note\">\(esc($0))</p>" } ?? ""
        let html = """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Password required</title><style>
        :root{color-scheme:light dark}body{font:16px system-ui,sans-serif;display:grid;place-items:center;min-height:100vh;margin:0}
        form{width:min(22rem,90vw);display:grid;gap:.75rem}h1{font-size:1.2rem;margin:0}
        input,button{font:inherit;padding:.6rem .75rem;border-radius:.5rem;border:1px solid #8886}
        button{background:#2563eb;color:#fff;border-color:#2563eb;cursor:pointer}.note{margin:0;color:#dc2626}
        </style></head><body><form method="post" action="\(Self.loginPath)"><h1>This link is password protected</h1>\(note)\(userField)
        <input type="password" name="password" placeholder="Password" autocomplete="current-password" autofocus required>
        <input type="hidden" name="next" value="\(esc(Self.safeNext(next)))"><button type="submit">Continue</button></form></body></html>
        """
        let csp = "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'"
        return .respond(status: status, headers: [("Content-Type", "text/html; charset=utf-8"), ("Cache-Control", "no-store"),
                                                  ("Content-Security-Policy", csp), ("X-Frame-Options", "DENY"),
                                                  ("X-Content-Type-Options", "nosniff")] + extra, body: Data(html.utf8))
    }
}
