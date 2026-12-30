import Foundation
import NoodleData
import Testing
@testable import NoodleApp

@Suite struct DatabaseImportTests {
    @MainActor @Test func aMixedProjectExplainsWhatWasLeftOut() async throws {
        let project = """
        <project>
        <data-source><jdbc-url>jdbc:postgresql://localhost/shop</jdbc-url></data-source>
        <data-source><jdbc-url>jdbc:postgresql://localhost/shop</jdbc-url></data-source>
        <data-source><jdbc-url>jdbc:mysql://reader@private.example/shop</jdbc-url></data-source>
        <data-source><jdbc-url>jdbc:unknown://private.example/shop</jdbc-url></data-source>
        <data-source/>
        </project>
        """
        let review = try ImportedDatabase.parse(Data(project.utf8))
        #expect(review.servers.map(\.database) == ["shop"])
        #expect(review.duplicates == 1 && review.logins == 1 && review.unsupported == 2)
        let note = try #require(review.notice)
        #expect(!note.contains("private.example") && !note.contains("reader"))
        let sheet = DataConnectSheet(store: DataStore(secrets: .memory()), review: review)
        ViewText(sheet, "Import").expect(shows: ["Embedded logins (1)", "Missing or unsupported addresses (2)", "Duplicates (1)", "Check the server"],
                                         hides: ["private.example", "reader@"])
        ViewText(sheet, "Import login").expect(shows: ["server address and login in Keychain so you can reconnect"], hides: ["SQLite file path"])
        let capture = await RenderHarness.render(sheet, name: "data-import-review", size: CGSize(width: 520, height: 570), compositeAppKitControls: false)
        #expect(capture.inkRatio > 0)
    }

    @Test func dbeaverCountsEachUnusableEntryOnlyOnce() throws {
        let project = """
        {"connections":{
          "one":{"driver":"mysql8","configuration":{"host":"localhost"}},
          "two":{"configuration":{"url":"jdbc:postgresql://reader@private.example/shop","host":"localhost"}},
          "three":{"driver":"other","configuration":{"host":"private.example"}},
          "four":{}}}
        """
        let review = try ImportedDatabase.parse(Data(project.utf8))
        #expect(review.servers.count == 1)
        #expect(review.logins == 1 && review.unsupported == 2 && review.duplicates == 0)
        let one = try ImportedDatabase.parse(Data("<project><jdbc-url>jdbc:mysql://localhost/shop</jdbc-url></project>".utf8))
        #expect(one.notice == nil)
    }

    @Test func anEntirelySkippedProjectExplainsWhyWithoutShowingTheAddress() {
        let project = "<project><jdbc-url>jdbc:mysql://reader@private.example/shop</jdbc-url></project>"
        let error = #expect(throws: DataRefusal.self) { try ImportedDatabase.parse(Data(project.utf8)) }
        #expect(error?.localizedDescription.contains(String(localized: "Embedded logins")) == true)
        #expect(error?.localizedDescription.contains("private.example") == false)
    }

    @Test func dataGripImportsOnlyAddressesAndDeduplicates() throws {
        let xml = """
        <project><component>
        <data-source name="not a label"><jdbc-url>jdbc:postgresql://db.example.com:5433/shop?sslmode=disable&amp;password=discard</jdbc-url></data-source>
        <data-source><jdbc-url><![CDATA[jdbc:postgresql://db.example.com:5433/shop]]></jdbc-url></data-source>
        <data-source><jdbc-url>jdbc:sqlserver://local:1433;databaseName=stats;user=discard</jdbc-url></data-source>
        <data-source><jdbc-url>jdbc:unknown://other/no</jdbc-url></data-source>
        </component></project>
        """
        let servers = try ImportedDatabase.parse(Data(xml.utf8)).servers
        #expect(servers.map(\.database) == ["shop", "stats"])
        let address = try servers[0].address(user: "reader", password: "")
        #expect(address.encryption == .verified && address.port == 5433 && address.text == "postgres://reader@db.example.com:5433/shop")
        #expect(servers[1].kind == .sqlserver)
    }

    @Test func dbeaverUsesTheURLWhenPresentAndOtherwiseTheServerFields() async throws {
        let json = """
        {"connections":{
          "one":{"driver":"mysql8","configuration":{"host":"localhost","database":"store","port":"3307"}},
          "two":{"driver":"postgres-jdbc","configuration":{"host":"wrong","url":"jdbc:clickhouse://local:8123/metrics"}},
          "three":{"driver":"mariadb","configuration":{"host":"db.example.com","port":3306,"database":"office"}},
          "four":{"driver":"mysql8","configuration":{"host":"user@other","port":1}}}}
        """
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(json.utf8).write(to: file)
        let found = try await ImportedDatabase.read(file).servers
        #expect(found.count == 3)
        #expect(found.contains { $0.kind == .clickhouse && $0.host == "local" })
        let server = try #require(found.first { $0.database == "store" })
        let made = try server.address(user: "reader", password: "fake@/:?#")
        #expect(made.port == 3307 && made.host == "localhost" && made.database == "store")
    }

    @Test(arguments: ["{}", "<broken>", "<!DOCTYPE x><jdbc-url>jdbc:mysql://host/shop</jdbc-url>",
                      "<jdbc-url>jdbc:mysql://name@example.com/shop</jdbc-url>", "<jdbc-url>jdbc:mysql://host:70000/shop</jdbc-url>",
                      "<jdbc-url>jdbc:postgresql://example.com/shop%3Foption</jdbc-url>"])
    func invalidInputDoesNotBecomeAConnection(_ text: String) {
        #expect(throws: DataRefusal.self) { try ImportedDatabase.parse(Data(text.utf8)) }
    }
}
