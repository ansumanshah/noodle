import NoodleCore
import Testing
@testable import NoodleData

/// A label and a column comment can carry the same personal details as a sampled value.
@Suite struct DataMetadataPrivacyTests {
    private var schema: DataSchema {
        var schema = Shop.schema
        schema.tables[0].columns[4] = ClickHouseReader.column([
            .string("payments"), .string("status"), .string("Enum8('new' = 1, 'demo@example.invalid' = 2)"),
            .string("Contact owner@example.invalid for help")
        ])
        schema.tables[0].columns[2].note = "Price in cents before tax"
        return schema
    }

    @Test func thePreviewAndInitialQuestionOmitPrivateMetadata() throws {
        let schema = schema
        let status = try #require(schema.column("payments.status"))
        #expect(status.values?.count == 2 && status.note != nil)
        let prompt = DataPrompt.system(schema, Shop.clock)
        let leaked = prompt.contains("@example.invalid") || schema.description.contains("@example.invalid")
        #expect(!leaked)
        #expect(prompt.contains("Price in cents before tax"))
        #expect(prompt.contains("values: IN, US"))
    }

    @Test func nestedTypesCannotSmuggleEnumLabelsIntoTheDescription() {
        var schema = schema
        schema.engine = .clickhouse
        schema.tables[0].columns.append(ClickHouseReader.column([
            .string("payments"), .string("labels"), .string("Array(Enum8('demo@example.invalid' = 1))"), .string("")
        ]))
        let leaked = schema.description.contains("@example.invalid")
        #expect(!leaked)
        #expect(schema.description.contains("payments.labels: array"))
    }

    @Test func contactDetailsInProseStayLocal() {
        #expect(!DataSchema.canShare(note: "Contact +1 (202) 555-0100 for details"))
        #expect(!DataSchema.canShare(note: "Temporary example0123456789"))
        #expect(!DataSchema.canShare(note: "Internal\nmultiline note"))
        #expect(DataSchema.canShare(note: "Price in cents before tax"))
    }

    @Test func askingForACorrectionDoesNotRepeatPrivateLabels() async throws {
        let model = DataModel { system, messages in
            let leaked = messages.contains { $0.text.contains("@example.invalid") }
            #expect(!leaked)
            if messages.count == 1 {
                return #"{"kind":"numbers","title":"Orders","measures":[{"name":"orders","source":"payments","count":"sum","field":"payments.amount_cents","divide_by":{"field":"payments.status","values":{"unknown":2}}}]}"#
            }
            #expect(messages.last?.text.contains("payments.status") == true)
            return #"{"kind":"cannot_answer","why":"Try a different status."}"#
        }
        let ask = AskData(schema: schema, clock: Shop.clock, model: model, rows: { _, _ in
            Issue.record("An invalid status reached the database")
            return []
        })
        #expect(try await ask.ask("Orders by status") == .cannotAnswer("Try a different status."))
    }

    @Test func filterRetriesKeepTheSameBoundary() async throws {
        let model = DataModel { system, messages in
            let leaked = system.contains("@example.invalid") || messages.contains { $0.text.contains("@example.invalid") }
            #expect(!leaked)
            if messages.count == 1 {
                return #"{"where":[{"field":"payments.status","op":"is","values":["unknown"]}],"sort":null}"#
            }
            #expect(messages.last?.text.contains("payments.status") == true)
            return #"{"where":[],"sort":null}"#
        }
        let filter = try await DataBrowse.ask("Only new payments", table: "payments", schema: schema, clock: Shop.clock, model: model)
        #expect(filter.conditions.isEmpty)
    }
}
