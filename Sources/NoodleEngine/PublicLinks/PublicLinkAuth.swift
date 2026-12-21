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
