import NoodleCore
import NoodleData
import SwiftUI

/// One table: a field that takes plain words, what it turned them into, and the rows.
struct DataTableView: View {
    let store: DataStore
    @Bindable var browser: DataBrowser
    @FocusState private var focused: Bool
    @State private var showingPreview = false

    var body: some View {
        VStack(spacing: 0) {
            if let problem = browser.problem { ErrorBanner(message: problem) { browser.problem = nil } }
            if let table = browser.shown {
                VStack(alignment: .leading, spacing: Space.s) {
                    find(table)
                    if !browser.draft.isEmpty && browser.work != .asking { destination }
                    summary(table)
                }
                .padding(.horizontal, Space.page).padding(.top, Space.xs).padding(.bottom, Space.s)
                rows(table)
            }
        }
        .motion(Motion.standard, value: browser.browse?.conditions)
        .motion(Motion.standard, value: browser.problem)
        .sheet(isPresented: $showingPreview) { DataRequestPreview(store: store, source: .filter(browser)) }
    }

    private var destination: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            if browser.localFilter != nil {
                Text("On this Mac").help("Noodle builds this filter without asking Claude.")
            } else if store.demo {
                Text("Example filter. Nothing is sent.")
            } else if let restriction = store.aiRestriction {
                Text(restriction)
            } else {
                Text("To Anthropic’s Claude")
                Spacer(minLength: 0)
                Button("Preview what’s sent") { showingPreview = true }.buttonStyle(.tonedLink)
            }
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func find(_ table: DataSchema.Table) -> some View {
        HStack(spacing: Space.s) {
            Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("", text: $browser.words, prompt: Text(hint(table)).foregroundStyle(.secondary)).textFieldStyle(.plain).labelsHidden()
                .accessibilityLabel("Describe the rows you want").focused($focused)
                .onSubmit { store.find(in: browser) }
            if browser.work == .asking {
                ProgressView().controlSize(.small)
                Button("Stop") { browser.stop() }.buttonStyle(.tonedLink)
            }
        }
        .padding(.horizontal, Space.m).frame(height: Control.height)
        .promptSurface(focused: focused)
        .contentShape(Rectangle()).onTapGesture { focused = true }
    }

    /// Shows what can be typed with the table's own words.
    private func hint(_ table: DataSchema.Table) -> String {
        guard let value = table.columns.lazy.compactMap({ $0.values?.first }).first else { return String(localized: "Describe the rows you want") }
        return String(localized: "Describe the rows you want, such as “\(value) last week”")
    }

    @ViewBuilder private func summary(_ table: DataSchema.Table) -> some View {
        if store.workspace.side == nil, browser.draft.isEmpty, browser.browse?.conditions.isEmpty == true,
           browser.problem == nil, browser.work != .asking, let question = store.chatQuestion {
            let prompt = DataQuestionButton(question: question) { store.fillChat(question) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.m) { choices(table).fixedSize(); Spacer(minLength: 0); prompt.fixedSize() }
                VStack(alignment: .leading, spacing: Space.xxs) { choices(table); prompt }
            }
        } else { choices(table) }
    }

    private func choices(_ table: DataSchema.Table) -> some View {
        WrapRow(spacing: Space.xs, lineSpacing: Space.xxs) {
            if !browser.before.isEmpty { Button("Back", systemImage: "chevron.left") { browser.back() }.buttonStyle(.tonedLink).padding(.trailing, Space.xs) }
            Text(counted).foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText())
            ForEach(Array((browser.browse?.conditions ?? []).enumerated()), id: \.element) { i, condition in
                Text(i == 0 ? "where" : "and").foregroundStyle(.secondary)
                Button { browser.remove(condition) } label: { DataChoiceLabel(text: condition.summary, removes: true) }
                    .buttonStyle(.plain).help("Remove this condition").accessibilityLabel("Remove \(condition.summary)").transition(.opacity)
            }
            if browser.rows.count >= DataBrowser.most { Text("showing the first \(DataBrowser.most.formatted()), filter to see others").foregroundStyle(.secondary) }
            if let order = browser.order { Text(Self.said(order, table)).foregroundStyle(.secondary) }
        }
        .font(.callout)
    }

    private var counted: String {
        guard let total = browser.total else { return browser.rows.isEmpty ? String(localized: "Reading…") : String(localized: "\(browser.rows.count.formatted())+ rows") }
        return total == 1 ? String(localized: "1 row") : String(localized: "\(total.formatted()) rows")
    }

    static func said(_ order: DataBrowse.Order, _ table: DataSchema.Table) -> String {
        let name = order.column.replacingOccurrences(of: "_", with: " ")
        if order.column == table.time { return order.ascending ? String(localized: "oldest first") : String(localized: "newest first") }
        return switch table.column(order.column)?.kind {
        case .time, .day: order.ascending ? String(localized: "by \(name), oldest first") : String(localized: "by \(name), newest first")
        case .number: order.ascending ? String(localized: "by \(name), lowest first") : String(localized: "by \(name), highest first")
        default: order.ascending ? String(localized: "by \(name), A to Z") : String(localized: "by \(name), Z to A")
        }
    }

    @ViewBuilder private func rows(_ table: DataSchema.Table) -> some View {
        if browser.rows.isEmpty, browser.work == nil, browser.total == 0 {
            EmptyState(symbol: "tablecells", title: String(localized: "No rows"), message: browser.browse?.conditions.isEmpty == false ? String(localized: "Nothing in \(table.name) fits. Remove a condition.") : String(localized: "\(table.name) is empty."))
        } else {
            DataRowsGrid(browser: browser, table: table, year: String(store.clock().today.text.prefix(4))) { row in
                browser.select(row)
                if row != nil { store.workspace.side = .row }
            }
            .opacity(browser.work == .reading && !browser.rows.isEmpty ? 0.5 : 1)
        }
    }
}

extension RowGrid.Column {
    /// Keys identify rows. Keep them with the labels and line up quantities on the right.
    init(_ column: DataSchema.Column, key: String?, links: Set<String>) {
        self.init(name: column.name, tip: [column.type, column.note].compactMap(\.self).joined(separator: "\n"),
                  isNumber: column.kind == .number && column.name != key && !links.contains(column.name))
    }
}

private struct DataRowsGrid: View {
    let browser: DataBrowser
    let table: DataSchema.Table
    let year: String
    let select: (Int?) -> Void
    @Environment(\.productTone) private var tone

    var body: some View {
        let rows = browser.rows, links = Set(table.parents.map(\.column))
        RowGrid(name: table.name, columns: table.columns.map { .init($0, key: table.key, links: links) },
                count: rows.count, round: browser.round,
                cell: { row, i in .init(rows[row].indices.contains(i) ? rows[row][i] : .null, table.columns[i], isLink: links.contains(table.columns[i].name), year: year) },
                order: browser.order.map { ($0.column, $0.ascending) }, selected: browser.selected, tone: tone,
                sort: { browser.sort($0, ascending: $1) }, select: select, reachedEnd: { browser.readMore() })
    }
}
