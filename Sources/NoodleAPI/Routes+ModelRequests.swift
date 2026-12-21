import Foundation
import NoodleCore

extension Handlers {
    /// Metadata about recent model calls, so another app, such as Packet, can read it. Not for containers.
    func modelRequestRoutes(_ table: inout RouteTable) {
        table.get("noodle/models/requests") { request, writer in
            guard !request.relayed else { return try await writer.text("Not available to containers\n", status: .forbidden) }
            try await writer.json(ModelRequestList(requests: ModelRequestLog.shared.snapshot()))
        }
    }
}
