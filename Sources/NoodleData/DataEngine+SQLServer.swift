import Foundation

/// How SQL Server writes things, from version 2017 on: newer words such as DATETRUNC are left out.
extension DataEngine {
    /// What a condition that is always so looks like. SQL Server has no yes and no of its own.
    var always: String { self == .sqlserver ? "1 = 1" : "true" }
    /// Every row counted, also past two billion.
    var allRows: String { self == .sqlserver ? "count_big(*)" : "count(*)" }

    /// The first `count` rows, which SQL Server writes in front and everyone else at the end.
    func top(_ count: Int) -> String { self == .sqlserver ? "top (\(count)) " : "" }
    func limit(_ count: Int) -> String { self == .sqlserver ? "" : " limit \(count)" }

    /// Some rows of a whole answer. SQL Server only skips rows that have an order.
    func page(_ limit: Int, offset: Int? = nil, isOrdered: Bool) -> String {
        guard self == .sqlserver else { return " limit \(limit)" + (offset.map { " offset \($0)" } ?? "") }
        return (isOrdered ? "" : " order by (select null)") + " offset \(offset ?? 0) rows fetch next \(limit) rows only"
    }

    /// A column of a type that cannot be compared, sorted or shown, as text. Everything else as it is.
    func readable(_ raw: String, _ column: DataSchema.Column) -> String {
        guard self == .sqlserver else { return raw }
        return switch column.type {
        case "long text", "xml": "cast(\(raw) as nvarchar(max))"
        case "sql_variant": "cast(\(raw) as nvarchar(4000))"
        case "uuid": "lower(cast(\(raw) as nvarchar(36)))"
        case "binary", "varbinary", "timestamp", "image": "lower(convert(varchar(max), convert(varbinary(1000), \(raw)), 1))"
        case "hierarchyid", "geography", "geometry", "custom": "\(raw).ToString()"
        default: raw
        }
    }

    // MARK: Times

    static func serverText(_ text: String) -> String { "N'" + text.replacingOccurrences(of: "'", with: "''") + "'" }

    /// Exact in upper and lower case and in accents, whatever the database's own order is.
    static func serverLabel(_ column: String, isBool: Bool) -> String {
        isBool ? "case when \(column) = 1 then N'true' when \(column) = 0 then N'false' end" : "cast(\(column) as nvarchar(4000)) collate Latin1_General_100_BIN2"
    }

    /// The wall clock in `zone`. Windows has names of its own for zones; one it lacks was refused before this.
    static func serverLocal(_ raw: String, _ column: DataSchema.Column, _ zone: String) -> String {
        let plain = "cast(\(raw) as datetime2)", name = DataZone.windows(zone) ?? "UTC"
        if column.kind == .day || column.isZoneless && name == "UTC" { return plain }
        let moved = "cast(\(raw) \(column.isZoneless ? "at time zone N'UTC' " : "")at time zone N'\(name)' as datetime2)"
        // Apps write the first or the last day there is for "never". Those have no other side to move to.
        return "case when \(raw) between \(serverDay("0001-01-03")) and \(serverDay("9999-12-29")) then \(moved) else \(plain) end"
    }

    static func serverInstant(ofDay raw: String, _ zone: String) -> String {
        let plain = "cast(\(raw) as datetime2)", name = DataZone.windows(zone) ?? "UTC"
        if name == "UTC" { return plain }
        return "case when \(plain) between \(serverDay("0001-01-03")) and \(serverDay("9999-12-29")) then cast(\(plain) at time zone N'\(name)' at time zone N'UTC' as datetime2) else \(plain) end"
    }

    static func serverDay(_ day: String) -> String { "cast('\(day)' as datetime2)" }

    static func serverStart(of span: DataPlan.Span, _ time: String) -> String {
        switch span {
        case .day: "convert(varchar(10), \(time), 23)"
        // The first day of year 1 was a Monday, so this does not depend on the server's own first day of the week.
        case .week: "convert(varchar(10), dateadd(day, -(datediff(day, \(serverDay("0001-01-01")), \(time)) % 7), \(time)), 23)"
        case .month: "convert(varchar(7), \(time), 23) + '-01'"
        }
    }
}
