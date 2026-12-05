import Foundation
import Testing
@testable import NoodleApp

@MainActor
struct StarAskTests {
    private static let start = #"{"Type":"container","Action":"start","Actor":{"ID":"1","Attributes":{"name":"compose-web-1"}}}"#

    @Test func notNowWaitsFourteenDaysThenAsksOnceMore() throws {
        let suite = "star-ask-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var now = Date(timeIntervalSince1970: 1_000_000)
        let ask = StarAsk(defaults: defaults, hasAsk: true) { now }
        let event = try JSONDecoder().decode(DockerEvent.self, from: Data(Self.start.utf8))

        ask.observe(event)
        #expect(ask.isShowing)
        ask.notNow()
        #expect(!ask.isShowing)

        now += StarAsk.snooze - 60
        ask.show()
        #expect(!ask.isShowing)

        now += 120
        ask.show()
        #expect(ask.isShowing)
        ask.notNow()

        // Two asks is the limit, however long it has been.
        now += StarAsk.snooze * 10
        let relaunched = StarAsk(defaults: defaults, hasAsk: true) { now }
        relaunched.show()
        #expect(!relaunched.isShowing)
    }

    @Test func starEndsItAndNoRepositoryMeansNoAsk() throws {
        let suite = "star-ask-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ask = StarAsk(defaults: defaults, hasAsk: true)
        ask.show()
        ask.starred()
        ask.show()
        #expect(!ask.isShowing)

        let silent = StarAsk(defaults: try #require(UserDefaults(suiteName: suite + "-silent")), hasAsk: false)
        silent.show()
        #expect(!silent.isShowing)
    }

    @Test func rule() {
        let now = Date()
        #expect(StarAsk.due(done: false, asks: 0, snoozedUntil: nil, now: now))
        #expect(!StarAsk.due(done: true, asks: 0, snoozedUntil: nil, now: now))
        #expect(!StarAsk.due(done: false, asks: 1, snoozedUntil: now + 1, now: now))
        #expect(StarAsk.due(done: false, asks: 1, snoozedUntil: now, now: now))
        #expect(!StarAsk.due(done: false, asks: 2, snoozedUntil: nil, now: now))
    }

    @Test func publicRepositoryLinkMustBeOnGitHub() {
        #expect(StarAsk.repositoryURL("https://github.com/owner/repo") != nil)
        #expect(StarAsk.repositoryURL("https://github.com/owner") == nil)
        #expect(StarAsk.repositoryURL("https://github.com.evil.example/owner/repo") == nil)
    }
}
