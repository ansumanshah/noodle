import CryptoKit
import Foundation
import Testing
@testable import NoodleEngine

@Suite struct PublicLinkPasswordTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func hashAcceptsOnlyTheRightPasswordAndSaltsEveryHash() {
        let a = PasswordHash(password: "correct horse", rounds: 1000), b = PasswordHash(password: "correct horse", rounds: 1000)
        #expect(a.verify("correct horse"))
        #expect(!a.verify("correct horsf") && !a.verify(""))
        #expect(a.salt != b.salt && a.hash != b.hash)
        #expect(a.hash.count == 32 && !a.hash.elementsEqual(Data("correct horse".utf8)))
    }

    @Test func cookieIsSignedExpiresAndRejectsTampering() {
        let signer = SessionSigner()
        let token = signer.issue(now: t0, lifetime: 100)
        #expect(signer.isValid(token, now: t0.addingTimeInterval(99)))
        #expect(!signer.isValid(token, now: t0.addingTimeInterval(101)))
        let parts = token.split(separator: ".")
        #expect(!signer.isValid("\(Int(t0.timeIntervalSince1970) + 99_999).\(parts[1])", now: t0))
        #expect(!signer.isValid(token + "0", now: t0) && !signer.isValid("", now: t0) && !signer.isValid("x.y", now: t0))
        #expect(!SessionSigner().isValid(token, now: t0), "another link's key must not validate it")
    }

    @Test func limiterLocksAfterFreeFailuresAndBacksOff() {
        let limiter = LoginLimiter(free: 3, base: 10, cap: 60)
        for _ in 0..<3 { limiter.recordFailure("ip", now: t0) }
        #expect(limiter.retryAfter("ip", now: t0) == nil)
        limiter.recordFailure("ip", now: t0)
        #expect(limiter.retryAfter("ip", now: t0) == 10)
        limiter.recordFailure("ip", now: t0)
        #expect(limiter.retryAfter("ip", now: t0) == 20)
        for _ in 0..<10 { limiter.recordFailure("ip", now: t0) }
        #expect(limiter.retryAfter("ip", now: t0) == 60)
        #expect(limiter.retryAfter("ip", now: t0.addingTimeInterval(61)) == nil)
        #expect(limiter.retryAfter("other", now: t0) == nil)
        limiter.recordSuccess("ip")
        limiter.recordFailure("ip", now: t0)
        #expect(limiter.retryAfter("ip", now: t0) == nil)
    }

    private func gate() -> LinkAuthGate {
        LinkAuthGate(password: PasswordHash(password: "open sesame", rounds: 1000), perIP: LoginLimiter(free: 2, base: 30, cap: 900))
    }
    private func get(_ target: String = "/", _ headers: [(name: String, value: String)] = []) -> LinkRequest {
        LinkRequest(method: "GET", target: target, headers: headers)
    }
    private func login(_ password: String, next: String = "/app?x=1", ip: String = "1.2.3.4") -> LinkRequest {
        let body = "password=\(password.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")&next=\(next.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")"
        return LinkRequest(method: "POST", target: LinkAuthGate.loginPath, headers: [(name: "CF-Connecting-IP", value: ip)], body: Data(body.utf8))
    }
    private func status(_ d: LinkDecision) -> Int? { if case .respond(let s, _, _) = d { return s } else { return nil } }
    private func header(_ d: LinkDecision, _ name: String) -> String? {
        if case .respond(_, let h, _) = d { return h.first { $0.0 == name }?.1 } else { return nil }
    }

    @Test func requestWithoutASessionGetsTheLoginPage() {
        let d = gate().decide(get("/secret"), now: t0)
        #expect(status(d) == 401)
        guard case .respond(_, _, let body) = d else { Issue.record("expected a page"); return }
        let html = String(decoding: body, as: UTF8.self)
        #expect(html.contains("type=\"password\"") && html.contains("name=\"next\" value=\"/secret\""))
        #expect(header(d, "WWW-Authenticate") == nil, "a login page, never a Basic-auth prompt")
    }

    @Test func rightPasswordSetsAHardenedCookieThatPassesAndIsStripped() {
        let g = gate()
        let d = g.decide(login("open sesame"), now: t0)
        #expect(status(d) == 303 && header(d, "Location") == "/app?x=1")
        let cookie = header(d, "Set-Cookie") ?? ""
        for flag in ["HttpOnly", "Secure", "SameSite=Lax", "Max-Age=86400"] { #expect(cookie.contains(flag)) }
        let pair = String(cookie.split(separator: ";")[0])
        let passed = g.decide(get("/", [(name: "Cookie", value: "a=b; \(pair)")]), now: t0.addingTimeInterval(60))
        guard case .pass(let headers) = passed else { Issue.record("expected pass"); return }
        #expect(headers.first { $0.name == "Cookie" }?.value == "a=b")
        #expect(status(g.decide(get("/", [(name: "Cookie", value: pair)]), now: t0.addingTimeInterval(90_000))) == 401)
    }

    @Test func wrongPasswordsLockOutAndEvenTheRightOneWaits() {
        let g = gate()
        #expect(status(g.decide(login("no"), now: t0)) == 401)
        #expect(status(g.decide(login("no"), now: t0)) == 401)
        let locked = g.decide(login("no"), now: t0)
        #expect(status(locked) == 429 && header(locked, "Retry-After") == "30")
        #expect(status(g.decide(login("open sesame"), now: t0.addingTimeInterval(5))) == 429)
        #expect(status(g.decide(login("open sesame", ip: "9.9.9.9"), now: t0.addingTimeInterval(5))) == 303)
        #expect(status(g.decide(login("open sesame"), now: t0.addingTimeInterval(31))) == 303)
    }

    @Test func redirectTargetCannotLeaveTheLink() {
        for bad in ["//evil.example", "https://evil.example", "/\\evil", "x", "/a\r\nSet-Cookie: x=1"] {
            #expect(LinkAuthGate.safeNext(bad) == "/")
        }
        #expect(LinkAuthGate.safeNext("/ok?a=b") == "/ok?a=b")
    }

    @Test func headParsingRoundTripsAndForcesClose() throws {
        let parsed = try #require(LinkHead.parse(Data("GET / HTTP/1.1\r\nHost: x\r\nConnection: keep-alive".utf8)))
        #expect(parsed.first == "GET / HTTP/1.1")
        let out = String(decoding: LinkHead.serialize(parsed.first, LinkHead.forcingClose(parsed.headers)), as: UTF8.self)
        #expect(out.contains("Connection: close") && !out.contains("keep-alive") && out.hasSuffix("\r\n\r\n"))
        #expect(LinkHead.parse(Data("GET / HTTP/1.1\nHost: x".utf8)) == nil)
    }
}
