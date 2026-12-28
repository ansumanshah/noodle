import AppKit
import NoodleCore
import SwiftUI

/// What the company decided for this Mac, and which databases were opened.
struct PrivacySettings: View {
    let env: AppEnvironment
    private let company: CompanySettings
    @State private var openings: [DatabaseOpening] = []
    nonisolated private static let shown = 100

    init(env: AppEnvironment, company: CompanySettings? = nil, openings: [DatabaseOpening] = []) {
        self.env = env
        self.company = company ?? (env.demo ? CompanySettings() : .current)
        _openings = State(initialValue: openings)
    }

    var body: some View {
        Form {
            if company.isManaged {
                Section("Set by your company") {
                    if company.isCloudAIOff { LabeledContent("Cloud AI", value: String(localized: "Off")) }
                    if let hosts = company.allowedDatabases {
                        LabeledContent("Databases") {
                            Text(hosts.isEmpty ? String(localized: "None allowed") : hosts.joined(separator: "\n")).textSelection(.enabled)
                        }
                    }
                    if company.areDatabaseCommandsOff { LabeledContent("Databases for commands and agents", value: String(localized: "Off")) }
                    if company.arePublicLinksOff { LabeledContent("Public links", value: String(localized: "Off")) }
                    if company.arePortsLocal { LabeledContent("Published ports", value: String(localized: "This Mac only")) }
                    if company.areUpdatesOff { LabeledContent("Updates", value: String(localized: "By your company")) }
                }
            }
            Section {
                if openings.isEmpty {
                    Text("No database was opened yet.").foregroundStyle(.secondary)
                }
                ForEach(Array(openings.enumerated()), id: \.offset) { DatabaseOpeningRow(opening: $0.element) }
            } header: {
                Text("Databases opened")
            } footer: {
                Text("Kept on this Mac. Passwords, questions and rows are never in it.")
            }
        }
        .formStyle(.grouped)
        .task {
            guard !env.demo, openings.isEmpty else { return }
            // A command or an agent can open one while this page shows; coming back to the app reads again.
            await read()
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) { await read() }
        }
    }

    private func read() async { openings = await Task.detached { DatabaseRecord.live.latest(Self.shown) }.value }
}

private struct DatabaseOpeningRow: View {
    let opening: DatabaseOpening

    var body: some View {
        LabeledContent {
            Text(opening.time, format: .dateTime.day().month(.abbreviated).hour().minute()).monospacedDigit()
        } label: {
            Text(place).lineLimit(1).truncationMode(.middle)
            Text(detail).foregroundStyle(opening.allowed ? Color.secondary : Status.errorInk)
        }
    }

    private var place: String {
        if opening.host.isEmpty { return (opening.database as NSString).lastPathComponent }
        return opening.database.isEmpty ? opening.host : "\(opening.database) · \(opening.host)"
    }

    private var detail: String {
        let opener = switch opening.by {
        case .app: String(localized: "in the app")
        case .command: String(localized: "by a command")
        case .agent: String(localized: "by an agent")
        }
        return opening.allowed ? "\(opening.kind), \(opener)" : String(localized: "\(opening.kind), \(opener). Not allowed by your company.")
    }
}
