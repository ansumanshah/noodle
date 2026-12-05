import AppKit
import Observation
import SwiftUI

/// Asks for a GitHub star after something worked: the first container start or the first finished chat reply.
/// Star ends it. Not Now (or letting it leave on its own) waits 14 days, and the second ask is the last.
@MainActor @Observable
final class StarAsk {
    /// Kept from the earlier one-time card, so people who already dismissed it are not asked again.
    static let doneKey = "firstContainerStartCardDismissed"
    static let asksKey = "starAskCount"
    static let snoozedUntilKey = "starAskSnoozedUntil"
    static let maximumAsks = 2
    /// Posted by the Models page when a chat reply finishes. Models has no handle on the app environment.
    static let chatReplied = Notification.Name("NoodleChatReplied")
    static let snooze: TimeInterval = 14 * 24 * 60 * 60

    private(set) var isShowing = false
    private let defaults: UserDefaults
    private let now: () -> Date
    /// With no repository to open there is nothing to ask.
    private let hasAsk: Bool

    init(defaults: UserDefaults = .standard, hasAsk: Bool = StarAsk.repository != nil, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults; self.hasAsk = hasAsk; self.now = now
        if DemoFlags.has("--demo-star") { isShowing = hasAsk }
    }

    static var repository: URL? {
        let value = Bundle.main.object(forInfoDictionaryKey: "NoodlePublicGitHubURL") as? String
        return repositoryURL(value)
    }

    static func repositoryURL(_ value: String?) -> URL? {
        guard let value, let parts = URLComponents(string: value),
              parts.scheme == "https", parts.host?.lowercased() == "github.com",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil,
              parts.path.split(separator: "/").count == 2 else { return nil }
        return parts.url
    }

    /// The whole rule, pure so it can be tested against any clock.
    static func due(done: Bool, asks: Int, snoozedUntil: Date?, now: Date) -> Bool {
        !done && asks < maximumAsks && (snoozedUntil.map { now >= $0 } ?? true)
    }

    func observe(_ event: DockerEvent) {
        guard event.type == "container", event.action == "start", event.actorName?.isEmpty == false else { return }
        show()
    }

    func show() {
        guard hasAsk, !isShowing,
              Self.due(done: defaults.bool(forKey: Self.doneKey), asks: defaults.integer(forKey: Self.asksKey),
                       snoozedUntil: defaults.object(forKey: Self.snoozedUntilKey) as? Date, now: now()) else { return }
        isShowing = true
    }

    func starred() {
        defaults.set(true, forKey: Self.doneKey)
        isShowing = false
    }

    func notNow() {
        guard isShowing else { return }
        let asks = defaults.integer(forKey: Self.asksKey) + 1
        defaults.set(asks, forKey: Self.asksKey)
        defaults.set(now().addingTimeInterval(Self.snooze), forKey: Self.snoozedUntilKey)
        if asks >= Self.maximumAsks { defaults.set(true, forKey: Self.doneKey) }
        isShowing = false
    }

    /// The permanent menu entry. It does not touch the ask's state.
    static func openRepository() {
        if let repository { NSWorkspace.shared.open(repository) }
    }
}

struct StarAskCard: View {
    let ask: StarAsk
    @Environment(\.productTone) private var tone

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Image(systemName: "star.fill")
                .foregroundStyle(tone.ink)
                .padding(Space.s)
                .background(tone.ink.opacity(0.14), in: .rect(cornerRadius: Radius.control))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s) {
                Text("Like Noodle?").font(.headline)
                Text("A GitHub star helps other people find it.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Star on GitHub", systemImage: "star") {
                        if let url = StarAsk.repository, NSWorkspace.shared.open(url) { ask.starred() }
                    }
                    .buttonStyle(.primaryAction)
                    Button("Not Now", action: ask.notNow).buttonStyle(.plain).fixedSize()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.panel)
        .frame(width: Control.noticeWidth, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: Radius.card, style: .continuous))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("star-ask")
        // It leaves by itself and counts as Not Now; the task is cancelled when the card goes away first.
        .task {
            try? await Task.sleep(for: Self.stay)
            if !Task.isCancelled, !DemoFlags.has("--demo-star") { ask.notNow() }
        }
    }

    static let stay: Duration = .seconds(20)
}
