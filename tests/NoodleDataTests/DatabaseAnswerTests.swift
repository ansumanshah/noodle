import Foundation
import NoodleCore
import Testing
@testable import NoodleData

@Suite struct DatabaseAnswerTests {
    private typealias Container = DatabaseRequest.Container

    private func container(_ name: String, inside: Int, outside: Int = 1, address: String = "127.0.0.1", _ environment: [String] = []) -> Container {
        Container(name: name, image: "\(name):1", ports: [.init(inside: inside, outside: outside, address: address)], environment: environment, command: [])
    }

    @Test func gatewayNeedsItsOwnPortAndBothKeys() async {
        let settings = ["VGW_BACKEND=posix", "ROOT_ACCESS_KEY=example", "ROOT_SECRET_KEY=example"]
        let places = [container("files", inside: 7070, settings),
                      container("web", inside: 7070, Array(settings.dropFirst())),
                      container("missing", inside: 7070, Array(settings.dropLast())),
                      container("other", inside: 9000, settings)]
        let reply = await DatabaseAnswer.reply(DatabaseRequest(.list, containers: places), record: DatabaseRecord(folder: nil))
        #expect(reply.databases.map(\.name) == ["files"])
    }

    private var all: [Container] {
        [container("cache", inside: 6379), container("files", inside: 9000), container("locked", inside: 5432, ["POSTGRES_PASSWORD_FILE=/run/secret"]),
         container("shop", inside: 5432, ["POSTGRES_PASSWORD=hunter2"]), container("away", inside: 5432, address: "192.168.1.5", ["POSTGRES_PASSWORD=x"]), container("web", inside: 80)]
    }

    @Test func onlyDatabasesThatCanBeOpenedAreListedAndNoPasswordComesBack() async throws {
        let reply = await DatabaseAnswer.reply(DatabaseRequest(.list, containers: all), record: DatabaseRecord(folder: nil))
        #expect(reply.databases == [.init(name: "cache", kind: "Redis", image: "cache:1"), .init(name: "shop", kind: "PostgreSQL", image: "shop:1")])
        #expect(!String(decoding: try JSONEncoder().encode(reply), as: UTF8.self).contains("hunter2"))
    }

    @Test func aNameThatCannotBeAskedSaysWhy() async {
        func error(_ name: String) async -> String {
            var request = DatabaseRequest(.tables, containers: all)
            request.name = name
            return await DatabaseAnswer.reply(request, record: DatabaseRecord(folder: nil)).error ?? ""
        }
        #expect(await error("nope") == "No running container is named nope. Databases running in Noodle: cache, shop.")
        #expect(await error("web").contains("is not a database Noodle knows"))
        #expect(await error("locked").contains("do not say how to sign in"))
        // Nothing listens on port 1.
        let unreachable = await error("shop")
        #expect(!unreachable.isEmpty && !unreachable.contains("hunter2"))
    }
}
