import Foundation
import Testing
@testable import NoodleData

@Suite struct DataChoicesTests {
    private func signups() throws -> DataPlan {
        try Shop.plan(#"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "users", "count": "rows", "where": [{"field": "users.country", "op": "is", "values": ["IN"]}]}]}"#)
    }

    @Test func periodsEndYesterdayAndCompareLikeWithLike() throws {
        #expect(DataPeriodChoice.last7.period(Shop.clock) == DataPeriod(from: "2026-12-13", to: "2026-12-19"))
        #expect(DataPeriodChoice.thisMonth.period(Shop.clock)?.before == DataPeriod(from: "2026-11-01", to: "2026-11-19"))
        #expect(DataPeriodChoice.lastMonth.period(Shop.clock)?.before == DataPeriod(from: "2026-10-01", to: "2026-10-31"))
        #expect(DataPeriodChoice.last7.period(Shop.clock)?.before == DataPeriod(from: "2026-12-06", to: "2026-12-12"))
        #expect(DataPeriod(from: "2026-03-01", to: "2026-03-30").before == DataPeriod(from: "2026-02-01", to: "2026-02-28"))
        let first = DataClock(today: try DataDay("2027-01-01"), zone: "UTC")
        #expect(DataPeriodChoice.thisMonth.period(first) == DataPeriod(from: "2027-01-01", to: "2027-01-01"))
        #expect(DataPeriodChoice.of(DataPeriod(from: "2026-11-01", to: "2026-11-30"), Shop.clock) == .lastMonth)
    }

    @Test func aClickChangesTheQuestionAndItStillWorks() throws {
        var plan = try signups()
        plan.setPeriod(DataPeriodChoice.last30.period(Shop.clock))
        plan.compareWith = plan.period?.before
        plan.setPeriod(DataPeriodChoice.lastMonth.period(Shop.clock))
        #expect(plan.compareWith == DataPeriod(from: "2026-10-01", to: "2026-10-31"))
        plan.counts = .people
        plan.add(field: "users.country", is: [.text("US")], schema: Shop.schema)
        #expect(plan.filters.map(\.summary) == ["country is US"])
        plan.per = .week
        plan.by = [.field("users.country")]
        #expect(throws: Never.self) { try DataQuery(plan, schema: Shop.schema, clock: Shop.clock) }
        plan.remove(plan.filters[0])
        #expect(plan.filters.isEmpty)
    }

    /// Payments can use the country of the person who paid; users cannot use a payment's status.
    @Test func onlyFieldsThatWorkAreOffered() throws {
        #expect(try signups().usableFields(Shop.schema) == ["users.country"])
        let payments = try Shop.plan(#"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "payments", "count": "rows"}]}"#)
        #expect(payments.usableFields(Shop.schema) == ["payments.status", "users.country"])
    }

    @Test func everyStarterRuns() throws {
        let starters = Shop.schema.starters(Shop.clock)
        #expect(starters.map(\.title) == ["New users by week", "People with payments each day", "Users by country"])
        for plan in starters { _ = try DataQuery(plan, schema: Shop.schema, clock: Shop.clock) }
    }

    /// The dates of two periods never meet, so one of the two choices gives way.
    @Test func comparingAndTimeDoNotMix() throws {
        var plan = try signups()
        plan.setPeriod(DataPeriodChoice.last30.period(Shop.clock))
        plan.setSpan(.week)
        plan.compare(with: plan.period?.before)
        #expect(plan.per == nil && plan.compareWith != nil)
        plan.setSpan(.day)
        #expect(plan.compareWith == nil)
    }

    @Test func oneGroupCanBeLookedAtAlone() throws {
        var plan = try signups()
        plan.remove(plan.filters[0])
        plan.by = [.field("users.country")]
        let india = try #require(plan.only("IN", schema: Shop.schema, clock: Shop.clock))
        #expect(india.by.isEmpty && india.per == .week && india.filters.map(\.summary) == ["country is IN"])
        #expect(plan.only("Unknown", schema: Shop.schema, clock: Shop.clock) == nil)
        #expect(india.only("IN", schema: Shop.schema, clock: Shop.clock) == nil)
    }

    @Test func suggestionsUseTheTablesOwnWords() {
        #expect(Shop.schema.suggestions.first == "Are there more new users than last month?")
    }

    @Test func conditionsReadInPlainWords() {
        let paid = DataCondition.did(.init(did: true, source: "payments", conditions: [.field("payments.status", .is, [.text("succeeded")])], times: 1, withinDays: 7))
        #expect(paid.summary == "has payments (status is succeeded) within 7 days")
        #expect(DataCondition.field("users.is_staff", .is, [.bool(false)]).summary == "not staff")
    }
}
