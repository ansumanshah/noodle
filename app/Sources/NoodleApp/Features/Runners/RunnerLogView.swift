import AppKit
import SwiftUI

/// A single match at a time, even for large logs. Return wraps around to the first match.
enum LogSearch {
    static func match(in text: String, query: String, after current: NSRange? = nil, backwards: Bool = false) -> NSRange? {
        guard !query.isEmpty else { return nil }
        let source = text as NSString
        let all = NSRange(location: 0, length: source.length)
        let options: NSString.CompareOptions = backwards ? [.caseInsensitive, .backwards] : [.caseInsensitive]
        var range = all
        if let current, NSMaxRange(current) <= source.length {
            range = backwards ? NSRange(location: 0, length: current.location)
                              : NSRange(location: NSMaxRange(current), length: source.length - NSMaxRange(current))
        }
        let found = source.range(of: query, options: options, range: range)
        if found.location != NSNotFound { return found }
        if range == all { return nil }
        let wrapped = source.range(of: query, options: options)
        return wrapped.location == NSNotFound ? nil : wrapped
    }
}

struct RunnerLogView: View {
    let text: String
    var live = false
    var jump: Int?
    var request = 0
    @State private var query = ""
    @State private var match: NSRange?
    @State private var following = true
    @State private var paused: String?
    @State private var revision = 0
    private var shown: String { paused ?? text }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                SearchField(prompt: String(localized: "Find in logs"), text: $query)
                    .onSubmit { find(next: true) }
                if !query.isEmpty {
                    if match == nil {
                        Text("No matches").foregroundStyle(.secondary).font(.callout)
                    } else {
                        Button { find(next: true, backwards: true) } label: { Image(systemName: "chevron.up") }
                            .accessibilityLabel("Previous match").help("Previous match")
                        Button { find(next: true) } label: { Image(systemName: "chevron.down") }
                            .accessibilityLabel("Next match").help("Next match")
                    }
                } else if live {
                    Toggle("Follow", isOn: $following).toggleStyle(.button)
                }
            }
            RunnerLogText(text: shown, selection: selection, follow: live && following && query.isEmpty, revision: revision)
                .box(padding: Space.s)
        }
        .onChange(of: following) { paused = following ? nil : text }
        .onChange(of: query) {
            if live && following { paused = query.isEmpty ? nil : shown }
            find()
        }
        .onChange(of: text) { if paused == nil && !query.isEmpty { find() } }
        .onChange(of: request) { query = ""; revision += 1 }
    }

    private var selection: NSRange? {
        if !query.isEmpty { return match }
        guard let jump, jump >= 0, jump < shown.utf16.count else { return nil }
        return (shown as NSString).lineRange(for: NSRange(location: jump, length: 0))
    }

    private func find(next: Bool = false, backwards: Bool = false) {
        match = LogSearch.match(in: shown, query: query, after: next ? match : nil, backwards: backwards)
        revision += 1
    }
}

/// AppKit lays out long text on demand and allows copying a selection across lines.
private struct RunnerLogText: NSViewRepresentable {
    let text: String
    let selection: NSRange?
    let follow: Bool
    let revision: Int

    final class Coordinator {
        var text: String?
        var selection: NSRange?
        var following = false
        var revision = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isRichText = false
            view.drawsBackground = false
            view.font = .monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
            view.textColor = .labelColor
            view.setAccessibilityLabel(String(localized: "Log"))
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let state = context.coordinator
        let changed = state.text != text
        guard changed || state.selection != selection || state.following != follow || state.revision != revision else { return }
        if changed { view.string = text; state.text = text }
        state.selection = selection
        state.revision = revision
        state.following = follow
        let all = NSRange(location: 0, length: text.utf16.count)
        view.textStorage?.removeAttribute(.backgroundColor, range: all)
        if let selection, NSMaxRange(selection) <= all.length {
            view.textStorage?.addAttribute(.backgroundColor, value: NSColor.unemphasizedSelectedTextBackgroundColor, range: selection)
            view.scrollRangeToVisible(selection)
        } else if follow {
            view.scrollToEndOfDocument(nil)
        }
    }
}
