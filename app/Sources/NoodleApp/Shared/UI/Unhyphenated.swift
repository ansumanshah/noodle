import SwiftUI

// In German and Spanish, macOS hyphenates a long word where it wraps, so an ID, path or command seemed to contain a
// hyphen it does not have. "zxx" is the language code for text in no human language, and has no hyphenation rules.
private let code = TypesettingLanguage.explicit(Locale.Language(identifier: "zxx"))

extension View {
    /// For IDs, paths, commands and other text that someone may copy by eye.
    func unhyphenated() -> some View { typesettingLanguage(code) }
}

extension Text {
    /// For IDs, paths, commands and other text that someone may copy by eye.
    func unhyphenated() -> Text { typesettingLanguage(code) }
}
