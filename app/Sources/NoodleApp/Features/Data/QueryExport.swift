import AppKit
import NoodleCore
import NoodleData

/// The particular result the user chose. Read the rows only after any save panel closes.
@MainActor struct QueryExport {
    private let store: DataStore
    private let console: DataConsole
    private let round: Int
    private let selected: Int?

    init(_ store: DataStore, _ console: DataConsole) {
        self.store = store
        self.console = console
        round = console.round
        selected = console.selected
    }

    func copy(to board: NSPasteboard) async throws {
        let text = try await prepare(.clipboard)
        try validate()
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string), item.setString(text, forType: .tabularText),
              item.setString("", forType: .init("org.nspasteboard.ConcealedType")) else { throw CocoaError(.fileWriteUnknown) }
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else { throw CocoaError(.fileWriteUnknown) }
    }

    func save(to url: URL) async throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "csv" else { throw CocoaError(.fileWriteInvalidFileName) }
        let text = try await prepare(.csv)
        try validate()
        guard let address = store.address else { throw CancellationError() }
        try await write(text, to: url, address: address)
    }

    private func validate() throws {
        try Task.checkCancellation()
        guard store.enforceAccess(), store.schema != nil, store.work != .connecting,
              store.connections == nil || store.connections?.current === store,
              store.workspace.current?.console === console,
              console.hasCurrentResult, console.round == round, console.selected == selected else { throw CancellationError() }
    }

    private func prepare(_ format: DataCSV.Format) async throws -> String {
        try validate()
        guard let output = console.output, let binding = store.currentBinding else { throw CancellationError() }
        let rows: [[JSONValue]]
        if format == .clipboard, let selected {
            guard output.rows.indices.contains(selected) else { throw CancellationError() }
            rows = [output.rows[selected]]
        } else { rows = output.rows }
        return try await binding.checked {
            try Task.checkCancellation()
            return DataCSV.encode(columns: output.columns, rows: rows, format: format)
        }
    }

    @concurrent private func write(_ text: String, to url: URL, address: DataAddress) async throws {
        if address.kind == .sqlite {
            let database = URL(fileURLWithPath: address.database).resolvingSymlinksInPath()
            guard database.path.caseInsensitiveCompare(url.resolvingSymlinksInPath().path) != .orderedSame else {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        let bytes = Data(text.utf8)
        try await validate()
        try Task.checkCancellation()
        try address.checkAllowed()
        try PrivateFile.write(bytes, to: url, ownFolder: false)
    }
}
