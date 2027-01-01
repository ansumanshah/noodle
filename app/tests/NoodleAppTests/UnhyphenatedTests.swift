import SwiftUI
import Testing
@testable import NoodleApp

/// A container ID that wraps must not gain a hyphen in languages whose words macOS hyphenates.
@MainActor struct UnhyphenatedTests {
    private static let id = "77ab02" + String(repeating: "a1b2c3", count: 10)

    private static func pixels(_ view: some View) throws -> Data {
        let renderer = ImageRenderer(content: view.foregroundStyle(.black).frame(width: 330).padding().background(.white))
        let image = try #require(renderer.cgImage)
        return try #require(image.dataProvider?.data) as Data
    }

    private static var text: Text { Text(verbatim: id).font(.callout.monospaced()) }

    @Test(arguments: ["de", "es"]) func wrappedIDHasNoHyphen(language: String) throws {
        let words = TypesettingLanguage.explicit(Locale.Language(identifier: language))
        let correct = try Self.pixels(Self.text.typesettingLanguage(.explicit(Locale.Language(identifier: "en"))))
        #expect(try Self.pixels(Self.text.typesettingLanguage(words)) != correct, "macOS no longer hyphenates; the helper can go")
        #expect(try Self.pixels(Self.text.unhyphenated().typesettingLanguage(words)) == correct)
        #expect(try Self.pixels(VStack { Self.text }.unhyphenated().typesettingLanguage(words)) == correct)
    }
}
