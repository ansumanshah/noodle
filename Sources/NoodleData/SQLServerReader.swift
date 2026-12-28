import Foundation
import NIOCore
import NIOPosix
import NoodleCore

/// SQL Server 2017 or newer, and Azure SQL. It has no transaction that only reads, so every statement is checked to be one question,
/// and runs in a transaction that is always taken back.
public actor SQLServerReader: DataReader {
    public nonisolated let address: DataAddress
    private var open: TDSLine?
    /// The server that answers, which may not be the one in the address.
    private var host: String?
    private var closing: Task<Void, Never>?
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private let onward: Onward

    init(_ address: DataAddress, onward: @escaping Onward = { _ in }) { self.address = address; self.onward = onward }
    deinit { open?.close() }

    public func table(_ sql: String, limit: Int, seconds: Int, zone _: String, named _: Bool) async throws -> DataTable {
        let checked = try SQLServerGuard.checked(sql)
        if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true }
        defer { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }
        do {
            try Task.checkCancellation()
            let line = try await line()
            _ = try await line.ask(Self.settings(limit: limit, seconds: seconds), limit: 0, seconds: 10)
            let found = try await line.ask(checked, limit: limit, seconds: seconds)
            _ = try await line.ask("if @@trancount > 0 rollback transaction", limit: 0, seconds: 10)
            closeSoon()
            return DataTable(columns: found.columns, rows: found.rows)
        } catch {
            // Closing takes back whatever was open.
            await close()
            throw Task.isCancelled ? CancellationError() : Self.explain(error, address)
        }
    }

    /// Committed rows only: a figure is never made of a change that is taken back a moment later. Snapshots would not wait for others, but a database has to allow them first.
    static func settings(limit: Int, seconds: Int) -> String {
        """
        set ansi_nulls, quoted_identifier, ansi_padding, ansi_warnings, arithabort, concat_null_yields_null on;
        set xact_abort on; set implicit_transactions off; set nocount on; set datefirst 1; set dateformat ymd; set language us_english;
        set lock_timeout \(seconds * 1000); set transaction isolation level read committed; set rowcount \(limit);
        begin transaction
        """
    }

    // MARK: Connecting

    private func line() async throws -> TDSLine {
        closing?.cancel()
        if let open, open.isOpen {
            // The company's list may have changed since.
            if let host, host != address.host { try onward(host) }
            return open
        }
        let (made, host) = try await TDSLine.connect(address, onward: onward)
        do {
            let found = try await made.ask("select cast(serverproperty('ProductMajorVersion') as int), cast(serverproperty('EngineEdition') as int), cast(serverproperty('ProductVersion') as nvarchar(60))", limit: 1, seconds: 10)
            guard let row = found.rows.first, row.count == 3 else { throw TDSProblem.nonsense }
            guard Self.isNewEnough(Int(row[0].int ?? 0), edition: Int(row[1].int ?? 0)) else {
                throw DataRefusal(String(localized: "This server runs version \(row[2].string ?? "?"). Noodle needs SQL Server 2017 (version 14) or Azure SQL, or newer."))
            }
        } catch {
            made.close()
            throw error
        }
        open = made
        self.host = host
        return made
    }

    /// Azure SQL always says 12, whatever it can do.
    static func isNewEnough(_ version: Int, edition: Int) -> Bool { version >= 14 || [5, 8, 12].contains(edition) }

    private func closeSoon() {
        closing?.cancel()
        closing = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30), tolerance: .seconds(5)) } catch { return }
            await self?.closeIfIdle()
        }
    }
    private func closeIfIdle() async { if !busy { await close() } }
    public func close() async {
        open?.close()
        open = nil
    }

    // MARK: Errors in plain words

    static func explain(_ error: any Error, _ address: DataAddress) -> any Error {
        if error is CancellationError || error is DataRefusal || error is CompanyRefusal { return error }
        if error is TDSLate { return DataRefusal(String(localized: "This took longer than 20 seconds, so it was stopped. A shorter period may help.")) }
        switch error as? TDSProblem {
        case .server(let messages)?: return DataRefusal(answered(messages, address))
        case .cannotEncrypt?: return DataRefusal(String(localized: "\(address.host) does not offer an encrypted connection, so Noodle did not send the password."))
        case .closed?: return DataRefusal(String(localized: "The connection to \(address.host) was closed. Try again."))
        case .nonsense?: return DataRefusal(String(localized: "\(address.host) did not answer the way SQL Server does. Check the address and the port."))
        case nil: break
        }
        if String(describing: error).localizedCaseInsensitiveContains("certificate") { return DataRefusal(PostgresReader.unverified) }
        return DataRefusal(String(localized: "Could not connect to \(address.host) on port \(String(address.port)). Check the address and that the database is running."))
    }

    private static func answered(_ messages: [TDSMessage], _ address: DataAddress) -> String {
        let said = messages.first?.text ?? ""
        for message in messages {
            switch message.number {
            // A database that is not there also ends as a refused login, so it comes first.
            case 4060, 911: return address.database.isEmpty ? String(localized: "The database answered: \(said)")
                : String(localized: "There is no database named \(address.database) on \(address.host), or this login may not use it.")
            case 916: return String(localized: "This login may not use the database \(address.database).")
            case 18452: return String(localized: "The server only takes Windows logins. Noodle needs a SQL login, a name and a password.")
            case 18456: return String(localized: "The database refused this user name or password.")
            case 229, 230: return String(localized: "This login may not read that table: \(message.text)")
            case 1222: return String(localized: "Something else is changing these rows and did not finish in time. Try again in a moment.")
            default: continue
            }
        }
        return String(localized: "The database answered: \(said)")
    }
}
