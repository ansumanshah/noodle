import Foundation
import NoodleEngine

extension Handlers {
    func containerEditRoutes(_ t: inout RouteTable) {
        let engine = self.engine
        t.post("containers/{id}/noodle/edit") { req, w in
            guard let request = try await req.json(ContainerEditRequest.self) else {
                throw EngineError.badRequest("container edit requires a JSON request")
            }
            try await w.json(try await engine.editContainer(req.param("id"), request: request))
        }
        t.post("containers/{id}/noodle/database") { req, w in
            guard !req.relayed, w.upgradeRequested == "noodle-database", let port = req.int("port") else {
                throw EngineError.badRequest("Expected a local database stream upgrade")
            }
            let stream = try await engine.openDatabaseStream(id: req.param("id"), port: port, inside: req.all("inside").compactMap(Int.init))
            defer { stream.close() }
            let raw = try await w.hijack(contentType: "application/octet-stream", protocolName: "noodle-database")
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    while let data = try await raw.inbox.next() { try await stream.write(Data(data.readableBytesView)) }
                }
                group.addTask {
                    while let data = try await stream.readChunk() { try await raw.write(data) }
                }
                defer { raw.close(); stream.close(); group.cancelAll() }
                _ = try await group.next()
            }
        }
        t.get("containers/{id}/noodle/ports") { req, w in
            try await w.json(try await engine.containerListeningPorts(req.param("id")))
        }
    }
}
