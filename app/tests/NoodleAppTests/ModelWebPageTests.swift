import Foundation
import Testing
import NoodleModels
@testable import NoodleApp

@MainActor @Suite struct ModelWebPageTests {
    private func page(_ name: String) throws -> ModelChatDocument {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).html")
        return try ModelWebPage.document(html: Data(contentsOf: file), url: try #require(URL(string: "https://example.com/\(name)")))
    }

    @Test func newsArticleKeepsTheStoryOnly() throws {
        let doc = try page("news")
        #expect(doc.name == "Harbor reopens after storm & repairs" && doc.source == "example.com")
        #expect(doc.text.contains("# Harbor reopens") && doc.text.contains("pier nine") && doc.text.contains("“It took longer"))
        for junk in ["SHOULD-NOT-APPEAR", "NAV-LINK", "RELATED-STORY-AD", "FOOTER-COPYRIGHT", "Site Banner"] { #expect(!doc.text.contains(junk)) }
    }

    @Test func docsPageKeepsHeadingsListsAndCode() throws {
        let doc = try page("docs")
        #expect(doc.text.contains("## Steps") && doc.text.contains("- Download the archive") && doc.text.contains("`widget init`"))
        #expect(doc.text.contains("```\n$ widget init\n  created widget.toml\n```"))
        for junk in ["DOCS-HEADER", "SIDEBAR-NAV", "DOCS-FOOTER"] { #expect(!doc.text.contains(junk)) }
    }

    @Test func readmePrefersTheArticle() throws {
        let doc = try page("readme")
        #expect(doc.text.contains("## Usage") && doc.text.contains("tool tidy ./downloads") && doc.text.contains("— dashes & flags"))
        for junk in ["GH-HEADER", "REPO-TABS", "GH-FOOTER"] { #expect(!doc.text.contains(junk)) }
    }

    @Test func chipStateShowsHostAndSize() throws {
        let doc = try page("docs")
        #expect(doc.detail.hasPrefix("example.com · "))
        #expect(doc.source == "example.com" && ModelChatDocument(name: "a", text: "b", pages: nil, truncated: false).source == nil)
    }

    @Test func linksAndPrivateHosts() {
        #expect(ModelWebPage.link(from: " https://a.dev/x ") != nil)
        #expect(ModelWebPage.link(from: "ftp://a.dev") == nil && ModelWebPage.link(from: "see https://a.dev") == nil && ModelWebPage.link(from: "file:///etc/passwd") == nil)
        let hosts = ["localhost", "127.0.0.1", "10.1.2.3", "192.168.0.9", "172.20.0.1", "169.254.1.1", "[::1]", "nas.local", "100.64.0.1", "::ffff:127.0.0.1"]
        for host in hosts { #expect(ModelWebPage.isPrivate(host: host)) }
        for host in ["example.com", "8.8.8.8", "172.32.0.1"] { #expect(!ModelWebPage.isPrivate(host: host)) }
    }

    @Test func namesThatResolveToPrivateAddressesAreCaught() async {
        #expect(await ModelWebPage.resolvesToPrivate("localhost"))
        #expect(await ModelWebPage.resolvesToPrivate("2130706433"))
    }

    @Test func connectedAddressDecidesWhetherContentIsWithheld() {
        #expect(ModelWebPage.refuses(remotes: ["93.184.216.34", "127.0.0.1"], host: "example.com", forModel: false))
        #expect(ModelWebPage.refuses(remotes: ["::1"], host: "example.com", forModel: true))
        #expect(!ModelWebPage.refuses(remotes: ["93.184.216.34"], host: "example.com", forModel: true))
        #expect(!ModelWebPage.refuses(remotes: ["127.0.0.1"], host: "localhost", forModel: false))
        #expect(ModelWebPage.refuses(remotes: ["127.0.0.1"], host: "localhost", forModel: true))
    }

    @Test func privateHostsIncludeTrailingDotAndSpelledOutLoopback() {
        for host in ["localhost.", "0:0:0:0:0:0:0:1", "[::1]", "::ffff:127.0.0.1", "fd00::1", "fe80::1", "not:an:address"] {
            #expect(ModelWebPage.isPrivate(host: host), "\(host)")
        }
        for host in ["example.com", "2606:4700:4700::1111", "8.8.8.8"] { #expect(!ModelWebPage.isPrivate(host: host), "\(host)") }
    }

    @Test func pageCannotForgeCodeBlockPlaceholders() throws {
        let filler = String(repeating: "Plain words that make the page long enough to read. ", count: 20)
        let html = "<html><body><main><p>\(filler)</p><p>start &#1;0&#1; \u{1}0\u{1} end</p><pre>code</pre></main></body></html>"
        let doc = try ModelWebPage.document(html: Data(html.utf8), url: URL(string: "https://a.dev")!)
        #expect(doc.text.components(separatedBy: "code").count == 2)
        #expect(!doc.text.contains("\u{1}"))
    }

    @Test func emptyPageIsExplained() {
        #expect(throws: (any Error).self) { try ModelWebPage.document(html: Data("<html><body><script>x</script></body></html>".utf8), url: URL(string: "https://a.dev")!) }
    }
}
