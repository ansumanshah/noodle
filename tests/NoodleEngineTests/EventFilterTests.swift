import Testing
@testable import NoodleEngine

@Suite struct EventFilterTests {
    func event(_ type: String, _ action: String, id: String, _ attributes: [String: String] = [:]) -> EventMessage {
        EventMessage(Type: type, Action: action, Actor: EventActor(ID: id, Attributes: attributes), time: 0, timeNano: 0)
    }

    @Test func containerFilterNarrowsEveryEventType() {
        let f = Filters(["container": ["web"]])
        #expect(Engine.eventMatches(event("container", "start", id: "abc", ["name": "web"]), f))
        #expect(Engine.eventMatches(event("container", "start", id: "abc", ["name": "web-2"]), f))
        #expect(!Engine.eventMatches(event("network", "create", id: "def", ["name": "net"]), f))
    }

    @Test func imageFilterMatchesWithOrWithoutTag() {
        let f = Filters(["image": ["alpine"]])
        #expect(Engine.eventMatches(event("container", "create", id: "abc", ["image": "alpine:3.22"]), f))
        #expect(Engine.eventMatches(event("image", "pull", id: "alpine:3.22", ["name": "alpine:3.22"]), f))
        #expect(!Engine.eventMatches(event("container", "create", id: "abc", ["image": "busybox"]), f))
    }

    @Test func execEventsMatchByPrefixAndScopeIsLocal() {
        #expect(Engine.eventMatches(event("container", "exec_start: sh -c true", id: "abc"), Filters(["event": ["exec_start"]])))
        #expect(!Engine.eventMatches(event("container", "start", id: "abc"), Filters(["event": ["sta"]])))
        #expect(Engine.eventMatches(event("container", "start", id: "abc"), Filters(["scope": ["local"]])))
        #expect(!Engine.eventMatches(event("container", "start", id: "abc"), Filters(["scope": ["swarm"]])))
    }
}
