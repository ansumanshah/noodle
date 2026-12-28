import Foundation
import NoodleCore
import Testing
@testable import NoodleData

/// What is kept from Claude, and what an answer admits about itself.
@Suite struct DataHonestyTests {
    @Test(arguments: [["Priya Shah", "Tom Reed"], ["Priya Shah", "Tom Reed", "", "Unassigned"], ["q7f3a9c21b04e55d8", "none"], ["+91 98200 12345"], ["a@b.example"]]) func valuesThatLookLikeSomeoneOrAKeyAreKept(_ values: [String]) {
        #expect(DataSchema.lookPersonal(values, in: "handled"))
    }
    @Test(arguments: [("place", ["India", "United States"]), ("plan", ["Pro Monthly", "Pro Yearly"]), ("status", ["in progress", "done"]), ("country", ["United States", "New Zealand"]),
                      ("event_name", ["signed_up", "onboarding_step_1_completed"]), ("company_size", ["1-10", "501-1000"]), ("cohort", ["2026-12-01"]),
                      ("payment_method", ["Credit Card", "Bank Transfer"]), ("industry", ["Real Estate", "Financial Services"]), ("team", ["", "None"])])
    func ordinaryValuesAreShown(_ column: String, _ values: [String]) { #expect(!DataSchema.lookPersonal(values, in: column)) }

    private func shop(_ change: (inout DataSchema.Table) -> Void) -> DataSchema {
        var schema = Shop.schema
        change(&schema.tables[0])
        return schema
    }
    private func notes(_ json: String, _ schema: DataSchema = Shop.schema) async throws -> [String] {
        try await AskData(schema: schema, clock: Shop.clock, model: DataModel { _, _ in "" }, rows: { _, _ in [] }).run(Shop.plan(json)).notes
    }
    private let revenue = #"{"kind": "numbers", "title": "t", "measures": [{"name": "Revenue", "source": "payments", "count": "sum", "field": "payments.amount_cents"}]}"#

    @Test func currenciesAreOnlyTrustedWhenAllAreKnown() async throws {
        let mixed = "Adds up amounts in different currencies.", unsure = "May add up amounts in different currencies."
        func said(_ values: [String]?, complete: Bool = true) async throws -> [String] {
            try await notes(revenue, shop { table in for i in table.columns.indices where table.columns[i].name == "currency" { (table.columns[i].values, table.columns[i].valuesAreComplete) = (values, complete) } }).filter { $0.contains("currencies") }
        }
        #expect(try await said(["USD"]).isEmpty)
        #expect(try await said(["USD", "JPY"]) == [mixed])
        #expect(try await said(nil) == [unsure])
        let total = shop { table in for i in table.columns.indices {
            if table.columns[i].name == "currency" { table.columns[i].values = ["USD", "JPY"] }
            if table.columns[i].name == "amount_cents" { table.columns[i].name = "total" }
        } }
        #expect(try await notes(revenue.replacingOccurrences(of: "amount_cents", with: "total"), total).contains(mixed))
        #expect(try await said(["USD"], complete: false) == [unsure])
    }

    @Test func wholeNumbersThatMayBeCentsAreSaid() async throws {
        let schema = shop { table in for i in table.columns.indices where table.columns[i].name == "amount_cents" { table.columns[i].name = "amount" } }
        #expect(try await notes(revenue.replacingOccurrences(of: "amount_cents", with: "amount"), schema).contains { $0.contains("100 times smaller") })
        #expect(try await !notes(revenue).contains { $0.contains("100 times smaller") })
    }

    @Test func whatTheSentenceLeavesOutIsSaidBelow() async throws {
        let funnel = #"{"kind": "funnel", "title": "t", "within_days": 7, "steps": [{"name": "Joined", "source": "users"}, {"name": "Paid", "source": "payments", "where": [{"field": "payments.status", "op": "is", "values": ["failed"]}]}]}"#
        #expect(try await notes(funnel) == ["“Paid” counts only payments where status is failed.", "All steps within 7 days of the first."])
        #expect(try await notes(revenue) == ["“Revenue” adds up “amount”."])
        #expect(try await notes(#"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "users", "count": "rows"}]}"#).isEmpty)
    }

    @Test func ofSeveralLinksTheBuyerIsMeantAndSaid() async throws {
        let schema = shop { table in
            table.parents = []
            table.link(.init(table: "users", column: "created_by", key: "id"))
            table.link(.init(table: "users", column: "user_id", key: "id"))
        }
        #expect(schema.tables[0].parents.map(\.column) == ["user_id"])
        #expect(try await notes(#"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "payments", "count": "people"}]}"#, schema) == ["Users are taken from “user id” in payments."])
    }

    @Test func aLinkIsOnlyMentionedWhenItIsUsed() async throws {
        let schema = shop { $0.parents[0].isOneOfSeveral = true }
        func said(_ by: String) async throws -> Int {
            try await notes("{\"kind\": \"numbers\", \"title\": \"t\", \"by\": [\"\(by)\"], \"measures\": [{\"name\": \"n\", \"source\": \"payments\", \"count\": \"rows\"}]}", schema).count
        }
        #expect(try await said("payments.user_id") == 0)
        #expect(try await said("users.country") == 1)
    }

    @Test func aLinkIsFoundInTheSQLOfEveryDatabase() {
        #expect(DataPlan.joins("`Sales Rep ID`", "select 1 from orders a left join users b on b.id = a.`Sales Rep ID` where 1 = 1"))
        #expect(DataPlan.joins("\"user_id\"", "on (b.id = a.\"user_id\")") && DataPlan.joins("user_id", "b.id = a.user_id") && !DataPlan.joins("user_id", "b.id = a.user_id_2"))
    }

    @Test func aLinkDeclaredTwiceIsNoChoice() {
        var table = DataSchema.Table(schema: "s", relation: "orders", columns: [], rows: 1)
        for column in ["user_id", "user_id"] { table.link(.init(table: "users", column: column, key: "id")) }
        #expect(table.parents.count == 1 && table.parents[0].isOneOfSeveral == false)
        table.link(.init(table: "users", column: "created_by", key: "id"))
        #expect(table.parents.map(\.column) == ["user_id"] && table.parents[0].isOneOfSeveral)
    }

    @Test func moneyIsRecognisedByWholeWords() {
        #expect(DataSource.isMoney("payments.platform_fee") && DataSource.isMoney("price") && !DataSource.isMoney("reviews.feedback_score"))
    }

    @Test func noLinkIsGuessedWhereItCouldMeetTheWrongRow() {
        func table(_ schema: String, _ name: String, _ columns: [String]) -> DataSchema.Table {
            DataSchema.Table(schema: schema, relation: name, columns: columns.map { Shop.column($0, "integer", .number) }, rows: 10)
        }
        var companies = [table("a", "users", ["id"]), table("b", "users", ["id"]), table("b", "orders", ["id", "user_id"]), table("c", "orders", ["id", "user_id"])]
        DataSchema.addLinksByName(&companies)
        #expect(companies[2].parents.map(\.table) == ["b.users"] && companies[3].parents.isEmpty)

        var shared = [table("public", "users", ["tenant_id", "id"]), table("public", "orders", ["id", "user_id"])]
        shared[0].keyRepeats = true
        DataSchema.addLinksByName(&shared)
        #expect(shared[1].parents.isEmpty)
        let people = #"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "users", "count": "people"}]}"#
        #expect(throws: DataRefusal.self) { try DataQuery(Shop.plan(people), schema: DataSchema(tables: shared, people: "users"), clock: Shop.clock) }
    }
}
