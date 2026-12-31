import NoodleCore
import Testing
@testable import NoodleApp

@MainActor @Suite struct DataCSVTests {
    @Test func copiedAnswerTreatsFormulasAsText() throws {
        var answer = try #require(DataDemo.weekly)
        for heading in [" =1+2", "\u{feff}@example", "\u{200B}-SUM(1)", "＋1+2", "\t=2"] {
            answer.rows = [[.string("2026-12-14"), .string(heading), .int(-42)]]
            let text = DataFormat.csv(answer)
            #expect(text.contains("'" + heading))
            #expect(text.hasSuffix("\n2026-12-14,-42\n"))
        }
    }

    @Test func copiedAnswerKeepsLineBreaksAndLargeNumbers() throws {
        var answer = try #require(DataDemo.weekly)
        answer.rows = [[.string("2026-12-14"), .string("north\r\nwest"), .double(1e20)]]
        #expect(DataFormat.csv(answer) == "week,\"north\r\nwest\"\n2026-12-14,1e+20\n")
    }

    @Test func preservesHeadersAndScalarTypes() {
        let csv = DataCSV.encode(columns: ["first, last", "名", "id", "amount", "flag", "blank", "missing"], rows: [
            [.string("A\"B"), .string("東京"), .int(Int64.max), .double(-0.00425), .bool(false), .string(""), .null],
        ])
        #expect(csv == "\"first, last\",名,id,amount,flag,blank,missing\n\"A\"\"B\",東京,9223372036854775807,-0.00425,false,\"\",\n")
    }

    @Test func keepsSignedNumbersAndEscapesSeparators() {
        let csv = DataCSV.encode(columns: ["=1+1", "x", "y"], rows: [
            [.string("-12.5"), .string("+3e8"), .string("a;=1")],
            [.string("@test"), .string("=2+1"), .string("1,2")],
        ])
        #expect(csv == "'=1+1,x,y\n-12.5,+3e8,\"a;=1\"\n'@test,'=2+1,\"1,2\"\n")
    }

    @Test func aPastedQuoteCannotHideAFormula() {
        let text = DataCSV.encode(columns: ["a", "b"], rows: [[.string("\"=1+1\""), .string("5\" pipe")]], format: .clipboard)
        #expect(text == "a\tb\n\"\"\"=1+1\"\"\"\t5\" pipe\n")
    }
}
