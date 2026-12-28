import AppKit
import SwiftUI

/// Plain text with its words in colour. No smart quotes or dashes: they break a query.
struct SQLEditor: NSViewRepresentable {
    @Binding var text: String
    @Environment(\.productTone) private var tone

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.font = Self.font
        view.textContainerInset = NSSize(width: Space.s, height: Space.m)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.setAccessibilityLabel(String(localized: "Query"))
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.editor = self
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text { view.string = text }
        color(view)
    }

    static let font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    private static let words = try? NSRegularExpression(pattern: #"\b(select|from|where|and|or|not|in|is|null|as|on|join|left|right|inner|outer|full|cross|group|order|by|having|limit|offset|asc|desc|distinct|case|when|then|else|end|with|union|all|exists|between|like|ilike|interval|true|false|over|partition)\b"#, options: .caseInsensitive)
    private static let quiet = try? NSRegularExpression(pattern: #"'(?:[^']|'')*'|--[^\n]*|/\*[\s\S]*?\*/"#)

    func color(_ view: NSTextView) {
        guard let storage = view.textStorage else { return }
        let all = NSRange(location: 0, length: storage.length), string = storage.string
        storage.beginEditing()
        storage.setAttributes([.font: Self.font, .foregroundColor: NSColor.labelColor], range: all)
        // Colours on every key press would slow down typing in a very long text.
        guard storage.length < 50_000 else { storage.endEditing(); return }
        Self.words?.enumerateMatches(in: string, range: all) { match, _, _ in
            if let match { storage.addAttribute(.foregroundColor, value: NSColor(tone.ink), range: match.range) }
        }
        // Text and comments last: a word inside them is not a keyword.
        Self.quiet?.enumerateMatches(in: string, range: all) { match, _, _ in
            if let match { storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: match.range) }
        }
        storage.endEditing()
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: SQLEditor
        init(_ editor: SQLEditor) { self.editor = editor }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, !view.hasMarkedText() else { return }
            editor.text = view.string
            editor.color(view)
        }
    }
}
