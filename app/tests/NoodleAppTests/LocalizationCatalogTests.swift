import Foundation
import Testing

/// The String Catalogs hold every key the code uses, and every shipped language has all of them with the same
/// placeholders. The shipped languages are `CFBundleLocalizations` in `app/Resources/Info.plist`.
/// Run `scripts/sync-app-strings.sh` to refresh the catalog.
@Suite struct LocalizationCatalogTests {
    private static let app = AppSources.root.deletingLastPathComponent().deletingLastPathComponent()
    private static let catalogs = [AppSources.root.appending(path: "Resources/Localizable.xcstrings"),
                                   app.appending(path: "Resources/InfoPlist.xcstrings")]
    /// The root package's folders whose words the app shows.
    private static let packageFolders = ["NoodleCore", "NoodleData", "NoodleModels", "NoodleRunners"].map {
        app.deletingLastPathComponent().appending(path: "Sources/\($0)")
    }

    private static func strings(_ catalog: URL) throws -> [String: [String: Any]] {
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])
        return try #require(json["strings"] as? [String: [String: Any]])
    }

    private static func languages() throws -> [String] {
        let data = try Data(contentsOf: app.appending(path: "Resources/Info.plist"))
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        return try #require(plist["CFBundleLocalizations"] as? [String]).filter { $0 != "en" }
    }

    /// Format specifiers by argument position, so a translation may reorder them with `%2$@` but not drop or retype one.
    static func placeholders(_ text: String) -> [String] {
        let specifier = /%(?:(\d+)\$)?[-+#0]*\d*(?:\.\d+)?((?:hh|h|ll|l|z|q)?[@dDiufFeEgGxXoscaA])/
        var next = 0
        return text.replacing("%%", with: "").matches(of: specifier).map { match in
            next += 1
            return "\(match.output.1.flatMap { Int($0) } ?? next):\(match.output.2)"
        }.sorted()
    }

    @Test func codeKeysAreInTheCatalog() throws {
        let keys = Set(try Self.strings(Self.catalogs[0]).keys)
        let pattern = try Regex(#"String\(localized: "((?:[^"\\]|\\.)*)"\)"#)
        let shared = try Self.packageFolders.flatMap { folder in
            try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }.map { folder.appending(path: $0) }
        }
        #expect(shared.contains { $0.lastPathComponent == "BrowserSignIn.swift" })
        var missing: [String] = []
        for file in AppSources.swiftFiles + shared {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: pattern) {
                let raw = String(match.output[1].substring ?? "")
                // JSON decodes the same escapes (\n, \") a Swift literal uses.
                let key = (try? JSONSerialization.jsonObject(with: Data("[\"\(raw)\"]".utf8)) as? [String])?.first ?? raw
                // Keys with interpolation are checked by scripts/sync-app-strings.sh, not here.
                if !raw.contains("\\(") && !keys.contains(key) { missing.append(key) }
            }
        }
        #expect(missing.isEmpty, "Missing from Localizable.xcstrings, run scripts/sync-app-strings.sh: \(missing)")
    }

    @Test func everyShippedLanguageHasEveryString() throws {
        let languages = try Self.languages()
        #expect(!languages.isEmpty)
        for catalog in Self.catalogs {
            for (key, entry) in try Self.strings(catalog) where entry["shouldTranslate"] as? Bool != false {
                let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
                func value(_ language: String) -> String? {
                    (localizations[language]?["stringUnit"] as? [String: Any])?["value"] as? String
                }
                // InfoPlist keys are names, so their English is the `en` value; elsewhere the key is the English.
                let english = value("en") ?? key
                for language in languages {
                    guard let translated = value(language), !translated.isEmpty else {
                        Issue.record("\(language) has no translation for “\(key)”")
                        continue
                    }
                    #expect(Self.placeholders(translated) == Self.placeholders(english),
                            "\(language) placeholders differ for “\(key)”: “\(translated)”")
                }
            }
        }
    }

    @Test func placeholdersAreComparedByArgument() {
        #expect(Self.placeholders("%@ has %lld") == Self.placeholders("%2$lld in %1$@"))
        #expect(Self.placeholders("%@ has %lld") != Self.placeholders("%lld has %@"))
        #expect(Self.placeholders("100%% of %@") == ["1:@"])
    }
}
