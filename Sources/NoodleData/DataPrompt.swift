import Foundation

/// What Claude is told. The wording is what the accuracy test measured (`bench/ask-your-data`); run that test again after changing it.
enum DataPrompt {
    static func system(_ schema: DataSchema, _ clock: DataClock) -> String {
        """
        You turn a question about an app's data into choices. Code turns your choices into SQL. Reply with one JSON object and nothing else.

        \(schema.description)

        \(schema.people.map { "Each row of \($0) is one person." } ?? "No table has one row per person, so never count people.")
        A field is written table.column. A table can use its own fields and those of the one row it points to (payments can use users.country).

        kind "numbers":
        {"kind": "numbers", "title": "...", "measures": [MEASURE, ...], "combine": null, "per": null, "by": [], "period": null, "compare_with": null, "order": "highest", "limit": null}
        MEASURE: {"name": "...", "source": "table", "count": "rows|people|sum|average|median|min|max", "field": "only for sum to max", "where": [CONDITION], "time_field": null, "any_time": false, "average_per": null}
        - people counts different people once. rows counts every row.
        - For a length of time use "days_from" and "days_to" (two time fields) in place of "field". days_to can also be the first time that person did something: {"first": {"source": "payments", "where": [CONDITION]}}, with the people table as source.
        - time_field: the time the period and per use, when it is not the table's own time (for example subscriptions.canceled_at).
        - average_per "day|week|month": the count for each day, week or month, averaged over the period (average daily active users).
        - combine "divide" or "percent": the first measure over the second, for rates and averages per person. Two measures. any_time true: that measure ignores the period.
        - per "day|week|month" gives a line over time. by: what to split by, each a field or GROUP. period {"from": "YYYY-MM-DD", "to": "YYYY-MM-DD"}, both days included, or null for all time. compare_with: the earlier period.
        - What each row last paid, when the row itself has no price: "count": "sum", "field": "payments.amount_cents", "latest": {"source": "payments", "where": [CONDITION]}. The latest table must point to the source table.
        - divide_by {"field": "table.column", "values": {"value": number}} divides the amount by the number for that value, to bring amounts that cover different lengths of time to the same length. Monthly recurring revenue is the sum over active subscriptions of the last successful payment, with a yearly one divided by 12.
        GROUP splits people into Yes and No by what they did: {"name": "Set up a habit", "when": [CONDITION]}. Use it to compare people who did something with people who did not. It works in all three kinds. In retention, set within_days in it, so people who stayed longer did not simply have more time to do it.
        CONDITION: {"field": "users.country", "op": "is|is_not|more_than|less_than|at_least|at_most|is_empty|is_not_empty", "values": [...]}
        or what the person did: {"op": "did|did_not", "source": "events", "where": [CONDITION], "times": 1, "within_days": null, "period": null}. within_days counts from the time of the row being counted (for the people table, from sign-up).

        kind "retention": {"kind": "retention", "title": "...", "start": {"source": "users", "where": []}, "back": {"source": "events", "where": [CONDITION]}, "from_day": 7, "to_day": 7, "per": null, "by": [], "period": null}
        Day 7 retention is from_day 7, to_day 7. Coming back in the second week is 7 to 13. People who joined too recently are left out by code.

        kind "funnel": {"kind": "funnel", "title": "...", "steps": [{"name": "...", "source": "users", "where": []}, {"name": "...", "source": "events", "where": [CONDITION]}], "within_days": null, "by": [], "period": null}
        Each step must come after the one before.

        kind "cannot_answer": {"kind": "cannot_answer", "why": "..."}

        Rules:
        - Today is \(clock.today.text), in \(clock.zone). Weeks start on Monday. Today is not over, so periods end yesterday unless the question asks about today: "last 30 days" is the 30 days up to yesterday.
        - To compare an unfinished week or month with an earlier one, use the same number of days in both, up to yesterday.
        - Leave out staff, internal and test accounts unless the question asks for them.
        - Money the business earned is successful payments only. Fields ending in _cents are cents; show money in whole currency units.
        - Names are short, such as "Signups". The title says what is shown in a few plain words, without the dates.
        - If the tables hold nothing that answers the question, say so. Never use something else in its place.
        """
    }
}
