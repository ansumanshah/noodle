import NoodleData
import SwiftUI

/// A local preview. Nothing in this sheet asks for a key, reads rows or submits the question.
struct DataRequestPreview: View {
    enum Source { case ask, chat, filter(DataBrowser) }
    let store: DataStore
    let source: Source
    @Environment(\.dismiss) private var dismiss

    private var filter: DataBrowser? {
        if case .filter(let browser) = source { browser } else { nil }
    }

    private var draft: String {
        switch source {
        case .ask: store.question.trimmingCharacters(in: .whitespacesAndNewlines)
        case .chat: store.chat.draft
        case .filter(let browser): browser.draft
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(filter == nil ? "Before you ask" : "Before you filter").font(.title3.weight(.semibold))
            if let restriction = store.aiRestriction {
                Text(restriction)
            } else if let schema = filter == nil ? store.schema : filter?.schema {
                if store.demo {
                    if case .chat = source { Text("Example chat. Nothing is sent.") } else { Text("Example question. Nothing is sent.") }
                } else {
                    switch source {
                    case .ask:
                        Text("Anthropic’s Claude receives new questions and table details. When Noodle can reuse a plan, it asks only the database. Result rows stay on this Mac.")
                    case .chat: Text("When you ask, Anthropic’s Claude receives your question and the table details below. Previous questions and result rows stay on this Mac.")
                    case .filter: Text("When you press Return, Anthropic’s Claude receives your filter and the table details below. Result rows stay on this Mac.")
                    }
                }
                if !draft.isEmpty {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(filter == nil ? "Question" : "Filter").font(.headline)
                        MonospacedBox(text: Text(verbatim: draft), maxHeight: DataMetrics.tileHeight)
                    }
                }
                DataSharedTables(store: store, schema: schema, filterTable: filter?.table)
                if !store.demo {
                    Text("If the first plan doesn’t fit, Noodle sends Claude the plan and the reason once for correction.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer(minLength: 0)
                Button("Done") { dismiss() }.buttonStyle(.primaryAction).keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(Space.page).frame(width: ToolServerMetrics.sheetWidth)
    }
}

struct DataSharedTables: View {
    let store: DataStore
    let schema: DataSchema
    var filterTable: String?

    var body: some View {
        let clock = store.clock()
        let subject = filterTable.map { "Table: \($0)" } ?? "People: \(schema.people ?? "–")"
        VStack(alignment: .leading, spacing: Space.xs) {
            Text("What Claude is told about your data").font(.headline)
            MonospacedBox(text: Text(verbatim: "Today: \(clock.today.text), \(clock.zone)\n\(subject)\n\n\(schema.description)"), maxHeight: DataMetrics.seenHeight)
            if store.address?.kind == .dynamodb { Text("Answers come from a copy in memory, at most five minutes old. Making it reads whole tables, which AWS charges for.").font(.caption).foregroundStyle(.secondary) }
            else if store.address?.kind.isCopied == true { Text("Answers come from a copy in memory, at most five minutes old.").font(.caption).foregroundStyle(.secondary) }
            if schema.leftOut > 0 { Text("\(schema.leftOut) smaller tables are left out.").font(.caption).foregroundStyle(.secondary) }
        }
    }
}
