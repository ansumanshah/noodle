import Foundation
import NoodleCore

/// Databases in Noodle's containers, for `noodle database` and the `database_*` MCP tools (ADR 0049). Only containers that
/// run in Noodle can be asked. A connection saved in the app is out of reach.
struct DatabaseClient: Sendable {
    let engine: ContainerEngine
    var helper = databaseHelperPath()
    /// An agent's questions are told apart from a person's in the record.
    var opener = DatabaseOpening.Opener.command

    /// A copy into memory of what a query needs can take a while.
    static let limit: TimeInterval = 120

    func ask(_ action: DatabaseRequest.Action, _ change: (inout DatabaseRequest) -> Void = { _ in }) throws -> DatabaseReply {
        var request = DatabaseRequest(action, containers: try containers())
        request.socketPath = engine.socketPath
        request.zone = TimeZone.current.identifier
        request.opener = opener
        change(&request)
        let reply = try send(request)
        if let error = reply.error { throw CLIError(error) }
        return reply
    }

    private func containers() throws -> [DatabaseRequest.Container] {
        try engine.list(all: false).compactMap { row in
            let ports = row.ports.filter { $0.proto == "tcp" }.map { DatabaseRequest.Port(inside: $0.containerPort, outside: $0.hostPort, address: $0.address) }
            // One removed since the list was made is no longer there to ask.
            guard !ports.isEmpty, let object = try? engine.object("/containers/\(row.id)/json") else {
                return ports.isEmpty ? DatabaseRequest.Container(name: row.name, image: row.image, ports: [], environment: [], command: []) : nil
            }
            let config = object["Config"] as? [String: Any] ?? [:]
            func words(_ key: String) -> [String] { config[key] as? [String] ?? [] }
            var container = DatabaseRequest.Container(name: row.name, image: row.image, ports: ports, environment: words("Env"), command: words("Entrypoint") + words("Cmd"))
            container.id = row.id
            return container
        }.sorted { $0.name < $1.name }
    }

    private func send(_ request: DatabaseRequest) throws -> DatabaseReply {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: helper)
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, FileHandle.nullDevice)
        do { try process.run() } catch { throw CLIError("This version of Noodle cannot open databases from the command line. Update Noodle.") }
        let overdue = Overdue()
        let deadline = DispatchWorkItem { if process.isRunning { overdue.mark(); kill(process.processIdentifier, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.limit, execute: deadline)
        // A helper that dies early must not take this process with it.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(request))
        try? input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        guard process.terminationStatus == 0, let reply = try? JSONDecoder().decode(DatabaseReply.self, from: data) else {
            throw CLIError(overdue.isMarked ? "The database did not answer within \(Int(Self.limit)) s, so the question was stopped." : "noodle-database stopped without an answer.")
        }
        return reply
    }

    private final class Overdue: @unchecked Sendable {
        private let lock = NSLock()
        private var marked = false
        var isMarked: Bool { lock.withLock { marked } }
        func mark() { lock.withLock { marked = true } }
    }
}

func databaseHelperPath() -> String {
    let places = noodledPlaces(beside: selfDirectory(), home: NSHomeDirectory()).map { URL(fileURLWithPath: $0).deletingLastPathComponent().path + "/noodle-database" }
    return places.first(where: FileManager.default.isExecutableFile) ?? places[0]
}
