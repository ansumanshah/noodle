import Foundation
@testable import NoodleCore
import NoodleData
import SwiftUI
import Testing
@testable import NoodleApp

extension DataTests {
    @Test func previewingAChatDraftIsLocalAndNeedsNoKey() async throws {
        let log = Log(), data = store(log)
        try await data.connect(Self.text, key: "")
        await data.settle()
        let reads = await log.sql
        let draft = "  How many people signed up last week?  "
        data.chat.text = draft
        let preview = DataRequestPreview(store: data, source: .chat)
        _ = await RenderHarness.render(DataChatView(store: data).environment(\.productTone, Route.data.tone), name: "chat-draft",
                                        size: CGSize(width: DataPane.sideWidth, height: 480), compositeAppKitControls: false)
        ViewText(DataChatView(store: data), "Chat").expect(shows: ["Preview what’s sent", "Anthropic"])
        let page = ViewText(preview, "Chat preview")
        page.expect(shows: ["How many people signed up last week?", "2026-12-20", "UTC", DataDemo.schema.description, "Anthropic"],
                    hides: ["Enter your key", "Disconnect", "Read Tables Again"])
        let image = await RenderHarness.render(preview, name: "data-chat-preview", size: CGSize(width: 520, height: 570), compositeAppKitControls: false)
        #expect(image.inkRatio > 0)
        #expect(data.chat.draft == "How many people signed up last week?")
        #expect(data.chat.text == draft && !data.asksForKey && !data.hasKey && data.chat.turns.isEmpty)
        #expect(await log.questions.isEmpty)
        #expect(await log.sql == reads)
        data.chat.text = "   "
        ViewText(preview, "Empty draft").expect(shows: ["users.country"], hides: ["How many people signed up last week?"])
    }

    @Test func theAskPageShowsWhereANewQuestionGoesBeforeAskingForAKey() async throws {
        let log = Log(), data = store(log)
        try await data.connect(Self.text, key: "")
        await data.settle()
        let reads = await log.sql
        data.question = "  How many people joined?  "
        data.chat.text = "Separate conversation"
        let page = DataPage(store: data)
        let notice = ["New questions go to Anthropic’s Claude", "Preview what’s sent"]
        ViewText(page, "Ask").expect(shows: notice)
        let preview = DataRequestPreview(store: data, source: .ask)
        ViewText(preview, "Ask preview").expect(
            shows: ["How many people joined?", "People: users", "payments.amount_cents", "reuse a plan"],
            hides: ["Separate conversation", "Enter your key"])
        let sample = store(Log())
        sample.fill(address: try #require(data.address), schema: DataDemo.schema, answer: nil, asked: data.question,
                    overview: DataDemo.overview, trend: nil, chosen: nil, rows: DataDemo.rows)
        _ = await RenderHarness.render(DataPage(store: sample).environment(\.productTone, Route.data.tone), name: "ask-destination",
                                       size: CGSize(width: 760, height: 600), compositeAppKitControls: false)
        var policy = CompanySettings()
        policy.isCloudAIOff = true
        CompanySettings.$testing.withValue(policy) {
            ViewText(page, "Managed Ask").expect(shows: ["turned off cloud AI"], hides: notice)
            ViewText(preview, "Managed Ask preview").expect(hides: ["users.country", "How many people joined?"])
        }
        #expect(data.question == "  How many people joined?  " && data.chat.text == "Separate conversation")
        #expect(!data.asksForKey && !data.hasKey)
        #expect(await log.questions.isEmpty)
        #expect(await log.sql == reads)
    }

    @Test func filterDestinationMatchesTheRequestBeforeReturn() async throws {
        let log = Log(), data = store(log, reply: #"{"where":[],"sort":null}"#)
        try await data.connect(Self.text, key: Self.key)
        await data.settle()
        data.workspace.open("payments")
        let browser = try #require(data.workspace.current?.browser)
        await browser.settle()
        let view = DataTableView(store: data, browser: browser)
        let cloud = ["To Anthropic’s Claude", "Preview what’s sent"]
        ViewText(view, "Idle filter").expect(hides: cloud + ["On this Mac"])
        browser.words = "  failed  "
        ViewText(view, "Known value").expect(shows: ["On this Mac"], hides: cloud)
        data.find(in: browser)
        await browser.settle()
        #expect(browser.browse?.conditions.map(\.summary) == ["status is failed"])
        browser.words = "  failed last week  "
        ViewText(view, "Described filter").expect(shows: cloud)
        data.chat.text = "Unrelated question"
        let preview = DataRequestPreview(store: data, source: .filter(browser))
        ViewText(preview, "Table filter preview").expect(
            shows: ["Before you filter", "failed last week", "Table: payments", "users.country", "Anthropic"],
            hides: ["Unrelated question", "People: users"])
        let sample = try #require(DataDemo.workspace(.chat).workspace.current?.browser)
        sample.words = browser.words
        _ = await RenderHarness.render(DataTableView(store: data, browser: sample).environment(\.productTone, Route.data.tone), name: "table-filter",
                                       size: CGSize(width: 520, height: 300), compositeAppKitControls: false)
        _ = await RenderHarness.render(preview, name: "table-filter-preview", size: CGSize(width: 520, height: 570), compositeAppKitControls: false)
        #expect(browser.words == "  failed last week  " && data.chat.text == "Unrelated question")
        var policy = CompanySettings()
        policy.isCloudAIOff = true
        CompanySettings.$testing.withValue(policy) {
            ViewText(preview, "Blocked filter preview").expect(hides: ["users.country", "failed last week"])
            ViewText(view, "Managed filter").expect(shows: ["turned off cloud AI"], hides: cloud)
        }
        #expect(await log.questions.isEmpty)
        data.find(in: browser)
        await browser.settle()
        #expect(await log.questions == ["failed last week"])
    }
}
