import Testing
@testable import NoodleCore
@testable import NoodleEngine

@Suite struct FilterMatchingTests {
    @Test func nameFilterIsAnUnanchoredRegularExpression() {
        let f = Filters(["name": ["^web$"]])
        #expect(f.nameMatches("web"))
        #expect(!f.nameMatches("web2"))
        #expect(Filters(["name": ["eb"]]).nameMatches("web2"))
    }

    @Test func leadingSlashFormMatches() {
        #expect(Filters(["name": ["^/web$"]]).nameMatches("web"))
    }

    @Test func invalidPatternMatchesNothing() {
        #expect(!Filters(["name": ["("]]).nameMatches("web"))
    }

    @Test func unknownKeysAreReported() {
        let f = Filters(["status": ["running"], "bogus": ["1"], "label!": ["a"]])
        #expect(f.firstUnknownKey(allowed: FilterKeys.containers) == "bogus")
        #expect(Filters(["label!": ["a"]]).firstUnknownKey(allowed: FilterKeys.containers) == nil)
    }
}

@Suite struct PortFilterTests {
    @Test func portsRangesAndProtocols() throws {
        #expect(try Filters(["publish": ["80"]]).portKeys("publish") == ["80/tcp"])
        #expect(try Filters(["publish": ["53/udp"]]).portKeys("publish") == ["53/udp"])
        #expect(try Filters(["expose": ["8000-8002/tcp"]]).portKeys("expose") == ["8000/tcp", "8001/tcp", "8002/tcp"])
        #expect(try Filters(["expose": ["80", "443"]]).portKeys("expose") == ["80/tcp", "443/tcp"])
    }

    @Test(arguments: ["", "x", "0", "70000", "9-8", "80/", "80/ftp", "1-2-3", "80/tcp/x"])
    func badTermsAreRefused(_ term: String) {
        #expect(throws: (any Error).self) { try Filters(["publish": [term]]).portKeys("publish") }
    }
}

@Suite struct LabelFilterTests {
    @Test func emptyKeyIsRejectedAndNeverCrashes() {
        #expect(LabelFilter("") == nil)
        #expect(LabelFilter("=v") == nil)
        #expect(Filters(["label": [""]]).firstInvalidLabel() == "")
        #expect(!Filters(["label": [""]]).matchLabels(["a": "b"]))
    }

    @Test func emptyValueIsAllowedAndExact() {
        #expect(LabelFilter("a=")?.value == "")
        #expect(Filters(["label": ["a="]]).matchLabels(["a": ""]))
        #expect(!Filters(["label": ["a="]]).matchLabels(["a": "b"]))
        #expect(Filters(["label": ["a"]]).matchLabels(["a": "b"]))
        #expect(Filters(["label!": ["a=b"]]).matchLabels(["a": "c"]))
    }
}
