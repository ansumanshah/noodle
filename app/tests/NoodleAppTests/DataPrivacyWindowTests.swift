import AppKit
@testable import NoodleCore
import Security
import SQLite3
import SwiftUI
import Testing
@testable import NoodleApp

/// Opt in to a real password-free SQLite file and a new, isolated Keychain item.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_PRIVACY_WINDOW"] == "1"))
func savedDatabasePrivacyWindow() async throws {
    let file = Fixture.home.appendingPathComponent("qa-\(UUID().uuidString).db")
    defer { try? FileManager.default.removeItem(at: file) }
    var db: OpaquePointer?
    try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
    let created = sqlite3_exec(db, "CREATE TABLE orders (id INTEGER PRIMARY KEY, amount INTEGER); INSERT INTO orders VALUES (1, 42)", nil, nil, nil)
    sqlite3_close(db)
    try #require(created == SQLITE_OK)
    let id = UUID(), vault = ToolServerSecrets.keychain
    let isolated = ToolServerSecrets(load: { $0 == id ? vault.load(id) : [:] }, save: { key, values in
        guard key == id else { throw CancellationError() }
        try vault.save(id, values)
    })
    defer { try? vault.save(id, [:]) }
    let initial = DataStore(id: id, secrets: isolated)
    try await initial.connect(file.path, key: "")
    await initial.settle()

    // Reproduce the previous release's label on this test's item only.
    let match: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "dev.getnoodle.tools", kSecAttrAccount as String: id.uuidString]
    func label() -> String? {
        var query = match
        query[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return (item as? [String: Any])?[kSecAttrLabel as String] as? String
    }
    try #require(label() == "Noodle")
    let oldLabel = [kSecAttrLabel as String: "Noodle tools"]
    try #require(SecItemUpdate(match as CFDictionary, oldLabel as CFDictionary) == errSecSuccess)
    try #require(label() == "Noodle tools")
    let store = DataStore(id: id, secrets: isolated)
    try #require(store.isSaved)
    #expect(label() == "Noodle")
    await store.open()
    await store.settle()
    try #require(store.schema?.table("orders") != nil)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: WorkspaceStyle.defaultWindowSize),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = NSHostingView(rootView: DataWorkspacePage(store: store).environment(\.productTone, Route.data.tone))
    window.orderBack(nil)
    try #require(window.isVisible)
    store.workspace.open("orders")
    let browser = try #require(store.workspace.current?.browser)
    await browser.settle()
    try #require(browser.rows.first?.last == .int(42))
    store.workspace.newQuery("select amount from orders")
    let console = try #require(store.workspace.current?.console)
    store.run(console)
    while console.isRunning { await Task.yield() }
    try #require(console.output?.rows == [[.int(42)]])
    window.displayIfNeeded()
    let restricted = CompanySettings { $0 == .allowedDatabases ? [String]() : nil }
    await CompanySettings.$testing.withValue(restricted) {
        await store.open()
        window.displayIfNeeded()
        #expect(browser.rows.isEmpty && store.schema == nil && console.output == nil)
        #expect(store.isSaved && store.problem?.contains("company") == true)
    }
    await store.open()
    await store.settle()
    #expect(store.schema?.table("orders") != nil)
    #expect(store.workspace.current?.console?.text == "select amount from orders")
    #expect(console.output == nil)
    #expect(store.release())
    #expect(vault.load(id).isEmpty && !vault.isBlocked(id))
    #expect(label() == nil)
}
