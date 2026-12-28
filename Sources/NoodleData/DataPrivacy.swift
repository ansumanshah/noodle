import Foundation

/// Which columns have values that may be shown to Claude. When in doubt, none.
extension DataSchema {
    /// Names whose values are about a person or are secret. Their values are never read, let alone sent.
    static func isPersonal(_ column: String, in table: String = "") -> Bool {
        let name = column.lowercased()
        if ["email", "mail", "phone", "mobile", "address", "street", "password", "passwd", "passcode", "secret", "token", "hash", "salt", "ssn", "passport", "birth", "surname", "firstname",
            "lastname", "fullname", "username", "displayname", "nickname", "iban", "card", "apikey", "credential", "whatsapp", "note", "comment", "message", "body", "bio", "url"].contains(where: name.contains) { return true }
        // What a key and value store or a bucket calls everything it holds. It says nothing about what is in there.
        if ["value", "item", "folder"].contains(name) { return true }
        let words = words(column)
        // Only these whole names describe labels. A prefix such as service must never exempt service_api_key.
        if words == ["event", "key"] || words == ["plan", "key"] { return false }
        if words.contains(where: isPerson) { return true }
        // `plan_name` is a plan; `sales_name` or the name in `customers` is likely a person.
        guard words.last == "name" else { return false }
        return words.count > 1 ? thingWords.isDisjoint(with: words) : Self.words(table).contains { isPerson($0) || ["people", "accounts", "profiles"].contains($0) }
    }

    /// Values that are someone's name, a phone number or a key, whatever their column is called. One is enough to keep them all.
    static func lookPersonal(_ values: [String], in column: String) -> Bool {
        if values.contains(where: { $0.count > 40 || $0.contains("@") || $0.contains("\n") || isPhone($0) || isKey($0) }) { return true }
        // "Priya Shah, Tom Reed" are people; "India, United States" and the plans "Pro Monthly, Pro Yearly" are not.
        guard thingWords.isDisjoint(with: words(column)) else { return false }
        let named = values.filter { !["", "-", "unassigned", "none", "unknown", "n/a", "na", "null", "other", "nobody", "tbd"].contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }
        return !named.isEmpty && named.allSatisfy { value in
            let parts = value.split(separator: " ")
            return (2...4).contains(parts.count) && parts.allSatisfy { $0.first?.isUppercase == true && $0.allSatisfy { $0.isLetter || ".'’-".contains($0) } }
        }
    }

    /// A note can be a sentence, so check individual words for keys as well as the whole note for contact details.
    static func canShare(note: String) -> Bool {
        guard !note.contains("@"), !note.contains(where: \.isNewline) else { return false }
        let numbers = note.split { !$0.isNumber && !"+-(). ".contains($0) }
        guard !numbers.contains(where: { isPhone($0.trimmingCharacters(in: .whitespaces)) }) else { return false }
        return !note.split(whereSeparator: \.isWhitespace).contains { isKey(String($0)) }
    }

    /// Not a range such as 501-1000, nor a day.
    private static func isPhone(_ value: String) -> Bool { value.count(where: \.isNumber) >= (value.hasPrefix("+") ? 7 : 9) && value.allSatisfy { $0.isNumber || "+-(). ".contains($0) } }
    /// One long unbroken run of letters and digits; `onboarding_step_1_completed` is words.
    private static func isKey(_ value: String) -> Bool {
        !value.contains(" ") && value.split { !$0.isLetter && !$0.isNumber }.contains { $0.count >= 12 && $0.contains(where: \.isNumber) && $0.contains(where: \.isLetter) }
    }

    /// `createdBy` and `created_by` are both created, by.
    private static func words(_ name: String) -> [String] {
        name.replacing(/([a-z0-9])([A-Z])/) { "\($0.output.1)_\($0.output.2)" }.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    private static func isPerson(_ word: String) -> Bool { personWords.contains(word) || word.hasSuffix("s") && personWords.contains(String(word.dropLast())) }
    private static let personWords: Set<String> = Set("""
        by ip author owner assignee assigned contact customer client user person member employee manager agent rep seller buyer doctor teacher student patient driver guest host coach reviewer approver
        recipient sender signature therapist technician salesperson salesman instructor attorney lawyer nurse stylist trainer physician dentist surgeon staff worker operator engineer tutor mentor advisor
        adviser consultant officer contractor supervisor barber cleaner courier rider landlord tenant applicant candidate spouse cashier clerk waiter broker creator editor writer artist performer organizer
        speaker planner inspector auditor referrer fname lname mname initials tel fax telegram handle dob key pwd pin otp cert certificate
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let thingWords: Set<String> = ["plan", "product", "event", "country", "city", "state", "region", "category", "feature", "status", "app", "device", "browser", "os", "platform", "currency", "campaign",
                                                  "channel", "source", "type", "role", "tier", "page", "screen", "model", "segment", "store", "brand", "table", "job", "tag", "step",
                                                  "method", "industry", "department", "stage", "reason", "priority", "size", "group", "language", "service", "sector", "kind", "level"]

    /// Of several columns that point to the same table, the one that is most likely about the person a question means: who bought, not who typed it in.
    static func linkRank(_ column: String) -> Int {
        let words = Self.words(column)
        if !Set(["by", "staff", "assignee", "assigned", "agent", "rep", "manager", "admin", "approver", "reviewer", "editor", "operator", "referrer", "parent", "inviter"]).isDisjoint(with: words) { return 2 }
        return words.contains { peopleNames.contains($0) || ["buyer", "client", "person", "player", "subscriber", "patient", "student"].contains($0) } ? 0 : 1
    }
}

extension DataSchema.Column {
    /// Enums come from the table definition without going through the common-value sampler.
    /// Keep the full list for local filters and validation, including when it cannot be shared.
    func sharedValues(in table: String) -> [String]? {
        guard let values, !values.isEmpty, !DataSchema.isPersonal(name, in: table),
              !DataSchema.lookPersonal(values, in: name) else { return nil }
        return values
    }
}
