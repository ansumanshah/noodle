import Foundation
import NoodleCore

/// Answers one `DatabaseRequest`: the databases running in Noodle, their tables, or a query that reads.
public enum DatabaseAnswer {
    /// More than this is a download, not an answer.
    static let mostRows = 1_000

    public static func reply(_ request: DatabaseRequest, record: DatabaseRecord = .live) async -> DatabaseReply {
        var reply = DatabaseReply()
        do { try await fill(&reply, request, record) } catch {
            reply = DatabaseReply()
            reply.error = words(error)
        }
        return reply
    }

    private static func fill(_ reply: inout DatabaseReply, _ request: DatabaseRequest, _ record: DatabaseRecord) async throws {
        guard !CompanySettings.current.areDatabaseCommandsOff else { throw CompanyRefusal.databaseCommands }
        let opener: DatabaseOpening.Opener = request.opener == .agent ? .agent : .command, found = request.containers.compactMap(place)
        if request.action == .list {
            reply.databases = try found.map { DatabaseReply.Database(name: $0.name, kind: try DataAddress($0.address).kind.name, image: $0.image) }
            return
        }
        guard let place = found.first(where: { $0.name == request.name }) else { throw missing(request, found) }
        var address = try DataAddress(place.address)
        if let database = request.database { address = try address.choosing(database) }
        address = try await address.bound(to: place.id, socket: request.socketPath ?? NoodlePaths.resolve().socket.path)
        // A profile can change while the server answers. Even an error can include database names.
        do { try await read(&reply, request, address, opener, record) }
        catch {
            try address.checkAllowed(by: opener)
            throw error
        }
        try address.checkAllowed(by: opener)
    }

    private static func read(_ reply: inout DatabaseReply, _ request: DatabaseRequest, _ target: DataAddress,
                             _ opener: DatabaseOpening.Opener, _ record: DatabaseRecord) async throws {
        var address = target
        // A server nobody named a database for: its only one, or a choice to make.
        if address.database.isEmpty, [.mysql, .mongodb, .sqlserver].contains(address.kind) { address = try await only(address) { try $0.open(by: opener, record: record) } }
        let reader = try address.open(by: opener, record: record), notes = DataNotes()
        do {
            try await DataNotes.$current.withValue(notes) {
                if request.action == .tables { try await tables(&reply, reader) } else { try await query(&reply, reader, request) }
            }
        } catch {
            await reader.close()
            throw error
        }
        await reader.close()
        reply.notes += notes.all
        reply.language = address.kind.engine.name
    }

    private static func only(_ address: DataAddress, _ open: (DataAddress) throws -> any DataReader) async throws -> DataAddress {
        let reader = try open(address)
        do { _ = try await reader.schema() } catch let places as DataPlaces where places.names.count == 1 {
            await reader.close()
            return try address.choosing(places.names[0])
        } catch {
            await reader.close()
            throw error
        }
        await reader.close()
        return address
    }

    private static func tables(_ reply: inout DatabaseReply, _ reader: any DataReader) async throws {
        let schema = try await reader.schema()
        reply.description = schema.description
        reply.tables = schema.tables.map { table in
            DatabaseReply.Table(name: table.name, rows: table.rows, columns: table.columns.map { .init(name: $0.name, type: $0.type) })
        }
        if schema.leftOut > 0 { reply.notes.append("\(schema.leftOut) more tables are not listed.") }
        if reader.address.kind.isCopied {
            reply.notes.append("\(reader.address.kind.name) has no SQL. What a query needs is copied into memory and asked there as SQLite.")
        }
    }

    private static func query(_ reply: inout DatabaseReply, _ reader: any DataReader, _ request: DatabaseRequest) async throws {
        let limit = min(max(request.limit, 1), mostRows)
        let table = try await reader.run(request.sql, limit: limit + 1, zone: request.zone)
        reply.columns = table.columns
        reply.rows = Array(table.rows.prefix(limit))
        reply.hasMore = table.rows.count > limit
    }

    /// The same rules as the app: a port on this Mac, and settings that say how to sign in.
    private static func place(_ container: DatabaseRequest.Container) -> DataNearby? {
        container.ports.lazy.filter { DataNearby.isHere($0.address) }.compactMap { port in
            DataNearby.ports[port.inside].flatMap { DataNearby.address(container.environment, $0, port: port.outside, inside: port.inside, command: container.command) }
        }.first.map { DataNearby(id: container.id ?? "", name: container.name, image: container.image, address: $0) }
    }

    private static func missing(_ request: DatabaseRequest, _ found: [DataNearby]) -> DataRefusal {
        if let container = request.containers.first(where: { $0.name == request.name }) {
            let isDatabase = container.ports.contains { DataNearby.ports[$0.inside] != nil }
            return DataRefusal(isDatabase ? "\(request.name)'s settings do not say how to sign in, so Noodle cannot open it."
                : "\(request.name) is not a database Noodle knows, or its port is not published on this Mac.")
        }
        let names = found.map(\.name).joined(separator: ", ")
        return DataRefusal("No running container is named \(request.name). " + (names.isEmpty ? "No databases are running in Noodle." : "Databases running in Noodle: \(names)."))
    }

    /// `noodle-database`: one request on standard input, one reply on standard output.
    public static func serve() async -> Int32 {
        guard let input = try? FileHandle.standardInput.readToEnd(), let request = try? JSONDecoder().decode(DatabaseRequest.self, from: input),
              let output = try? JSONEncoder().encode(await reply(request)) else {
            FileHandle.standardError.write(Data("noodle-database is started by `noodle database`.\n".utf8))
            return 2
        }
        try? FileHandle.standardOutput.write(contentsOf: output)
        return 0
    }

    private static func words(_ error: any Error) -> String {
        guard let places = error as? DataPlaces else { return error.localizedDescription }
        let names = places.names.prefix(50).joined(separator: ", ")
        return (places.asked.isEmpty ? "There are several databases here." : "This login can read no tables in \(places.asked).") + " Choose one: \(names)."
    }
}
