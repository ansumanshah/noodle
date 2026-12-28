import Foundation
import NoodleCore

extension Engine {
    /// The public port identifies a publication. Never dial it. Open the guest socket first,
    /// then require the very same publication to still belong to the original container.
    public func openDatabaseStream(id: String, port: Int, inside: [Int]) async throws -> GuestStream {
        let gone = EngineError.conflict("The original database is no longer on this port.")
        guard let c = containers[id], c.status == .running, let endpoint = c.endpoints[c.primaryNetwork],
              let listener = listeners[id]?.first(where: {
                  $0.proto == "tcp" && $0.hostPort == port && inside.contains($0.containerPort)
                      && ["127.0.0.1", "0.0.0.0"].contains($0.hostIP)
              }), Self.publishTarget(hostIP: listener.hostIP, endpoint) == listener.containerIP else { throw gone }
        // Unlike ordinary port forwarding, wait for the guest's connect acknowledgement.
        let stream = try await runtime(for: c).guest.openStream(StreamOp.relayTCP, [
            "ip": .string(listener.containerIP), "port": .int(Int64(listener.containerPort))
        ])
        guard !Task.isCancelled, containers[id]?.status == .running,
              containers[id]?.endpoints[c.primaryNetwork] == endpoint,
              listeners[id]?.contains(where: { $0 === listener }) == true else {
            stream.close()
            throw gone
        }
        return stream
    }
}
