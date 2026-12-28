import Foundation

/// Lets one question through and nothing else. SQL Server has no transaction that only reads, so this is checked before anything is sent,
/// and what is sent is written again from the pieces that were checked: comments never reach the server.
struct SQLServerGuard {
    /// Words that change something, start a second statement, end the transaction or open another server. A linked server someone set up can still be read by its name. In brackets or quotes they are names.
    private static let refused: Set<String> = [
        "into", "insert", "update", "delete", "merge", "truncate", "drop", "alter", "create", "add", "rename", "grant", "revoke", "deny", "bulk", "backup", "restore", "load", "dump",
        "writetext", "updatetext", "readtext", "exec", "execute", "proc", "procedure", "trigger", "declare", "set", "use", "if", "while", "return", "goto", "print", "raiserror", "throw",
        "waitfor", "begin", "commit", "rollback", "save", "checkpoint", "revert", "setuser", "openrowset", "openquery", "opendatasource", "openxml", "dbcc", "kill", "shutdown",
        "reconfigure", "deallocate", "open", "close", "receive", "conversation", "updlock", "xlock", "tablockx",
    ]
    private static let joins: Set<String> = ["union", "all", "except", "intersect"]

    private let text: [Unicode.Scalar]
    private var at = 0
    private var made = String.UnicodeScalarView()
    private var depth = 0
    private var first = "", last = ""
    /// The one SELECT that is not inside brackets or after a UNION has been seen.
    private var hasMain = false

    /// The statement as it may be sent.
    static func checked(_ sql: String) throws -> String {
        var reading = SQLServerGuard(text: Array(sql.unicodeScalars))
        try reading.read()
        return String(reading.made).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private init(text: [Unicode.Scalar]) { self.text = text }

    private func peek(_ ahead: Int = 0) -> Unicode.Scalar? { at + ahead < text.count ? text[at + ahead] : nil }

    private mutating func read() throws {
        while let one = peek() {
            switch one {
            case "-" where peek(1) == "-":
                while let next = peek(), !["\n", "\r"].contains(next) { at += 1 }
                made.append(" ")
            case "/" where peek(1) == "*": try skipComment()
            case "'", "\"": try copyName(until: one)
            case "[": try copyName(until: "]")
            case ";":
                guard text[at...].allSatisfy({ $0 == ";" || $0.properties.isWhitespace }) || Self.isOnlyComments(text[at...]) else { throw Self.oneOnly }
                at = text.count
            case "(":
                try see("(")
                (depth, at) = (depth + 1, at + 1)
                made.append(one)
            case ")":
                guard depth > 0 else { throw DataRefusal(String(localized: "There is a ) without a ( before it.")) }
                (depth, at, last) = (depth - 1, at + 1, ")")
                made.append(one)
            case "{", "}": throw DataRefusal(String(localized: "Write the query without { and }."))
            case "0"..."9": try copyNumber()
            // `$5into t` is an amount of money and a word.
            case _ where one != "$" && Self.isWord(one): try copyWord()
            case _ where one.properties.isWhitespace: made.append(one.isASCII ? one : " "); at += 1
            case " "..."~":
                try see(String(one))
                made.append(one)
                at += 1
            default: throw DataRefusal(String(localized: "The sign \(String(one)) can only stand inside quotes."))
            }
        }
        guard !first.isEmpty else { throw Self.reading }
    }

    private static let oneOnly = DataRefusal(String(localized: "Only one statement at a time. Remove what comes after the semicolon."))
    private static let reading = DataRefusal(String(localized: "Noodle only reads. Start with SELECT, or with WITH and a SELECT after it."))
    private static let unfinished = DataRefusal(String(localized: "A quote, a bracket or a comment is not closed."))

    /// What starts here may stand here.
    private mutating func see(_ piece: String) throws {
        if first.isEmpty {
            guard ["select", "with", "("].contains(piece) else { throw Self.reading }
            (first, last, hasMain) = (piece, piece, piece != "with")
            return
        }
        if depth == 0, piece == "select", !Self.joins.contains(last) {
            guard !hasMain else { throw DataRefusal(String(localized: "Only one SELECT at a time. A second one goes in brackets or after UNION ALL.")) }
            hasMain = true
        }
        // WITH … (SELECT …): the brackets hold the main one.
        if depth == 0, piece == "(", last == ")" { hasMain = true }
        last = piece
    }

    /// From one mark to the next, where two of them mean the mark itself.
    private mutating func copyName(until end: Unicode.Scalar) throws {
        try see("name")
        repeat {
            made.append(text[at])
            at += 1
            while let next = peek(), next != end {
                guard next != "\0" else { throw Self.unfinished }
                made.append(next)
                at += 1
            }
            guard peek() == end else { throw Self.unfinished }
            made.append(end)
            at += 1
        } while peek() == end
    }

    /// Comments stand inside comments here, unlike elsewhere.
    private mutating func skipComment() throws {
        var open = 0
        repeat {
            guard let one = peek() else { throw Self.unfinished }
            if one == "/", peek(1) == "*" { (open, at) = (open + 1, at + 2) } else if one == "*", peek(1) == "/" { (open, at) = (open - 1, at + 2) } else { at += 1 }
        } while open > 0
        made.append(" ")
    }
    private static func isOnlyComments(_ rest: ArraySlice<Unicode.Scalar>) -> Bool {
        var reading = SQLServerGuard(text: Array(rest.filter { $0 != ";" }))
        while let one = reading.peek() {
            if one == "/", reading.peek(1) == "*" { guard (try? reading.skipComment()) != nil else { return false } } else if one == "-", reading.peek(1) == "-" {
                while let next = reading.peek(), !["\n", "\r"].contains(next) { reading.at += 1 }
            } else if one.properties.isWhitespace { reading.at += 1 } else { return false }
        }
        return true
    }

    /// `1into t` is a number and a word to the server, so a number has to end where it ends.
    private mutating func copyNumber() throws {
        try see("number")
        var number = ""
        while let next = peek(), next == "." || Self.isWord(next) || ["+", "-"].contains(next) && number.lowercased().hasSuffix("e") && !number.lowercased().hasPrefix("0x") {
            number.unicodeScalars.append(next)
            at += 1
        }
        guard number.wholeMatch(of: /0[xX][0-9a-fA-F]*|[0-9]+(\.[0-9]*)?([eE][+\-]?[0-9]+)?/) != nil else { throw DataRefusal(String(localized: "Put a space after the number in \(number).")) }
        made.append(contentsOf: number.unicodeScalars)
    }

    private mutating func copyWord() throws {
        var word = String.UnicodeScalarView()
        while let next = peek(), Self.isWord(next) { word.append(next); at += 1 }
        let plain = Self.plain(String(word))
        guard !Self.refused.contains(plain), !(plain == "value" && last == "next") else {
            throw DataRefusal(String(localized: "Noodle only reads, so \(String(word)) cannot be used here. If it is a name, write [\(String(word))]."))
        }
        try see(plain)
        made.append(contentsOf: word)
    }

    private static func isWord(_ one: Unicode.Scalar) -> Bool {
        if one.isASCII { return one.properties.isAlphabetic || ("0"..."9").contains(one) || ["_", "@", "#", "$"].contains(one) }
        return one.properties.isAlphabetic
    }
    /// The word a server might take this for: wide letters, letters with marks and an i without its dot are the same to some of them.
    private static func plain(_ word: String) -> String {
        word.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "ı", with: "i").folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
    }
}
