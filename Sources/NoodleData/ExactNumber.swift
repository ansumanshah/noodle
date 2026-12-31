import Foundation
import NoodleCore

/// Numbers with a whole part too long for JSON's own kinds. Rounding one changes an ID, so its digits stay as text.
enum ExactNumber {
    /// A `Double` holds every whole number of up to 15 digits.
    private static let exactDigits = 15

    static func value(_ text: String) -> JSONValue {
        if let whole = Int64(text) { return .int(whole) }
        guard !isLong(text.utf8), let number = Double(text) else { return .string(text) }
        return .double(number)
    }

    /// JSON with quotes around each number that decoding would round. Text and keys stay as they are.
    static func quoted(_ json: Data) -> Data {
        var made = Data()
        var copied = json.startIndex, at = json.startIndex
        var isText = false
        while at < json.endIndex {
            let byte = json[at]
            if isText {
                if byte == UInt8(ascii: "\\") { at += 1 } else if byte == UInt8(ascii: "\"") { isText = false }
                at += 1
            } else if byte == UInt8(ascii: "\"") {
                isText = true
                at += 1
            } else if isPart(byte), byte == UInt8(ascii: "-") || isDigit(byte) {
                let end = json[at...].firstIndex { !isPart($0) } ?? json.endIndex
                let number = json[at..<end]
                if isLong(number), Int64(String(decoding: number, as: UTF8.self)) == nil {
                    made.append(json[copied..<at])
                    made.append(UInt8(ascii: "\""))
                    made.append(number)
                    made.append(UInt8(ascii: "\""))
                    copied = end
                }
                at = end
            } else { at += 1 }
        }
        guard copied != json.startIndex else { return json }
        made.append(json[copied...])
        return made
    }

    /// Charts and comparisons need a number. Rounding is fine there.
    static func measured(_ value: JSONValue) -> JSONValue {
        guard case .string(let text) = value, isLong(text.utf8), let number = Double(text) else { return value }
        return .double(number)
    }

    /// Written out in digits, with more of them before the point than a `Double` keeps. One with an exponent was rounded already.
    private static func isLong(_ number: some Sequence<UInt8>) -> Bool {
        var digits = 0, isWhole = true
        for (i, byte) in number.enumerated() {
            if isDigit(byte) { if isWhole { digits += 1 } } else if byte == UInt8(ascii: ".") { isWhole = false } else if i > 0 || byte != UInt8(ascii: "-") { return false }
        }
        return digits > exactDigits
    }
    private static func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }
    private static func isPart(_ byte: UInt8) -> Bool { isDigit(byte) || "+-.eE".utf8.contains(byte) }
}
