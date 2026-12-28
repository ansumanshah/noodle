import Foundation
import NoodleCore
import Testing
@testable import NoodleApp

/// Connections > Compose projects: allow a project and take it back.
@MainActor @Suite struct ModelProjectsTests {
    @Test func aProjectIsAllowedAndTakenBack() async throws {
        let store = ModelProjectsStore(service: DemoDocker(mode: .normal))
        #expect(store.projects == nil)
        await store.load()
        let notes = try #require(store.projects?.first { $0.state == .waiting })
        #expect(!notes.mayUseModels)
        await store.set(notes, allowed: true)
        #expect(store.projects?.first { $0.id == notes.id }?.state == .allowed)
        // `models:` in the file does not win over the person's no.
        let shop = try #require(store.projects?.first { $0.state == .asked })
        await store.set(shop, allowed: false)
        #expect(store.projects?.first { $0.id == shop.id }?.state == .refused)
        #expect(store.problem == nil && store.changing == nil)
    }

    @Test func theEngineIsAskedForTheListAndToldTheChoice() async throws {
        func list(_ state: String) -> String { #"[{"name":"shop","folder":"/p/shop","state":"\#(state)"}]"# }
        let engine = AnsweringSocket([.init(status: 200, body: list("waiting")), .init(status: 204), .init(status: 200, body: list("allowed")),
                                      .init(status: 500, body: #"{"message":"disk is full"}"#), .init(status: 200, body: list("allowed"))])
        let store = ModelProjectsStore(service: DockerAPI(path: engine.path))
        await store.load()
        let shop = try #require(store.projects?.first)
        #expect(shop == .init(name: "shop", folder: "/p/shop", state: .waiting))
        await store.set(shop, allowed: true)
        #expect(store.projects?.first?.state == .allowed && store.problem == nil)
        await store.set(shop, allowed: false)
        #expect(store.projects?.first?.state == .allowed && store.problem == "shop: disk is full")

        let asked = engine.asked
        let get = "GET /noodle/models/projects HTTP/1.1", post = "POST /noodle/models/projects HTTP/1.1"
        #expect(asked.map(\.line) == [get, post, get, post, get])
        struct Choice: Decodable, Equatable { var name: String; var folder: String; var allowed: Bool }
        let told = try asked.filter { $0.line == post }.map { try JSONDecoder().decode(Choice.self, from: Data($0.body.utf8)) }
        #expect(told == [.init(name: "shop", folder: "/p/shop", allowed: true), .init(name: "shop", folder: "/p/shop", allowed: false)])
    }

    @Test func aFailedChangeSaysWhyAndKeepsTheList() async throws {
        let store = ModelProjectsStore(service: DockerAPI(path: "/nonexistent/noodle.sock"))
        await store.load()
        #expect(store.projects == nil)
        await store.set(.init(name: "shop", folder: "/x", state: .asked), allowed: false)
        #expect(store.problem?.hasPrefix("shop: ") == true && store.changing == nil)
    }
}
