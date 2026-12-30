import NoodleCore
import NoodleData
import SwiftUI

/// The chosen row in full, or a chat about the data.
struct DataSidePanel: View {
    let store: DataStore
    @Bindable var workspace: DataWorkspace

    var body: some View {
        @Bindable var chat = store.chat
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.xxs) {
                DataSideTab(title: String(localized: "Row"), selected: workspace.side == .row) { workspace.side = .row }
                DataSideTab(title: String(localized: "Chat"), selected: workspace.side == .chat) { workspace.side = .chat }
                Spacer(minLength: 0)
                if workspace.side == .chat, !store.demo {
                    Toggle("On this Mac", isOn: $chat.onDevice).toggleStyle(.switch).controlSize(.mini)
                        .disabled(chat.isAsking).help("Use Apple Intelligence for this table. No question goes to Claude while this is on.")
                        .accessibilityIdentifier("database-chat-local")
                }
                Button("Close", systemImage: "xmark") { workspace.side = nil }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).hoverFill()
            }
            .frame(minHeight: Control.height)
            .padding(.horizontal, Space.panel).padding(.vertical, Space.s)
            if workspace.side == .chat { DataChatView(store: store) } else { row }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .motion(Motion.snappy, value: workspace.side)
    }

    @ViewBuilder private var row: some View {
        if let browser = workspace.current?.browser, let table = browser.shown, let i = browser.selected, browser.rows.indices.contains(i) {
            DataRowView(browser: browser, table: table, row: browser.rows[i], year: String(store.clock().today.text.prefix(4)))
        } else { Text("Select a row to see all of it.").font(.callout).foregroundStyle(.secondary).padding(Space.panel) }
    }
}

private struct DataSideTab: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.productTone) private var tone
    var body: some View {
        Button(action: action) {
            Text(title).font(.callout.weight(selected ? .semibold : .regular)).foregroundStyle(selected ? AnyShapeStyle(tone.ink) : AnyShapeStyle(.secondary))
                .padding(.horizontal, Space.s).frame(height: Control.chipHeight).background(selected ? tone.soft : .clear, in: .rect(cornerRadius: Radius.control, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        .padding(.leading, title == String(localized: "Row") ? -Space.s : 0)
    }
}

/// Every column of one row, and the rows of other tables that belong to it.
struct DataRowView: View {
    let browser: DataBrowser
    let table: DataSchema.Table
    let row: [JSONValue]
    let year: String
    @Environment(\.productTone) private var tone

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                VStack(alignment: .leading, spacing: Space.m) {
                    ForEach(Array(table.columns.enumerated()), id: \.element.name) { i, column in
                        let cell = RowGrid.Cell(row.indices.contains(i) ? row[i] : .null, column, year: year)
                        VStack(alignment: .leading, spacing: Space.xxs / 2) {
                            Text(column.name).font(.callout).foregroundStyle(.secondary)
                            Text(cell.text).foregroundStyle(cell.look == .empty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary)).monospacedDigit()
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if !browser.links.isEmpty {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("Belongs with").font(.headline)
                        ForEach(browser.links) { link in
                            Button { browser.follow(link) } label: { label(link) }.buttonStyle(.plain).hoverFill(outset: Space.xs)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.panel).padding(.vertical, Space.s)
        }
    }

    private func label(_ link: DataLink) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            VStack(alignment: .leading, spacing: Space.xxs / 2) {
                Text(link.isParent ? String(localized: "\(link.table), one row") : link.table).foregroundStyle(tone.ink)
                if let said = said(link) { Text(said).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 0)
            if let count = link.count { Text(count.formatted()).monospacedDigit().foregroundStyle(.secondary) }
            Image(systemName: "arrow.right").imageScale(.small).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .padding(.vertical, Space.xxs).contentShape(Rectangle())
    }

    /// The few words that tell which row it is.
    private func said(_ link: DataLink) -> String? {
        guard let row = link.row, let other = browser.schema?.table(link.table) else { return nil }
        let texts = other.columns.enumerated().filter { [.text, .time, .day].contains($0.element.kind) }.prefix(3).compactMap { i, column -> String? in
            guard row.indices.contains(i) else { return nil }
            let cell = RowGrid.Cell(row[i], column, year: year)
            return cell.look == .empty ? nil : String(cell.text.prefix(40))
        }
        return texts.isEmpty ? nil : texts.joined(separator: ", ")
    }
}

/// Questions in plain words. A chart opens the answer and its choices on the Ask page.
struct DataChatView: View {
    let store: DataStore
    @State private var showingPreview = false
    @State private var position = ScrollPosition(edge: .bottom)
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var chat = store.chat
        let restriction = chat.onDevice ? nil : store.aiRestriction
        let needsTable = chat.onDevice && store.chatTable == nil
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    if chat.turns.isEmpty {
                        if chat.onDevice { localStart } else { start }
                    }
                    ForEach(chat.turns) { turn in result(turn) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Space.s)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollPosition($position)
            .onChange(of: chat.turns.last?.id) { position.scrollTo(edge: .bottom) }
            .onChange(of: chat.isAsking) { position.scrollTo(edge: .bottom) }
            if chat.onDevice || !chat.turns.isEmpty, let question = store.chatQuestion {
                DataQuestionButton(question: question, followUp: chat.turns.last?.answer != nil) {
                    store.fillChat(question)
                    focused = true
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Space.s)
            }
            HStack(alignment: .bottom, spacing: Space.xs) {
                TextField("", text: $chat.text, prompt: Text("Ask about your data").foregroundStyle(.secondary), axis: .vertical)
                    .textFieldStyle(.plain).font(.title3).lineLimit(1...4).labelsHidden().accessibilityLabel("Ask about your data")
                    .focused($focused).onSubmit { store.askInChat() }
                    .task {
                        guard !chat.text.isEmpty else { return }
                        // Let AppKit attach the editor before asking it to take focus from the table filter.
                        await Task.yield()
                        if !Task.isCancelled { focused = true }
                    }
                    .padding(.leading, Space.s).frame(minHeight: Control.height)
                if chat.isAsking {
                    Button("Stop") { chat.stop() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction)
                } else {
                    Button("Send", systemImage: "arrow.up.circle.fill", action: store.askInChat)
                        .labelStyle(.iconOnly).font(.title).buttonStyle(.tonedLink).frame(width: Control.height, height: Control.height)
                        .disabled(store.demo || restriction != nil || needsTable || chat.draft.isEmpty)
                        .help("Send (Return)").accessibilityIdentifier("database-chat-send")
                }
            }
            .padding(Space.xs).promptSurface(focused: focused)
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                if chat.onDevice {
                    if let table = store.chatTable { Text("On this Mac · \(table.name)") }
                    else { Text("Select a table to ask on this Mac.") }
                } else if let restriction { Text(restriction) }
                else {
                    if store.demo { Text("Example chat. Nothing is sent.") }
                    else {
                        Text("To Anthropic’s Claude")
                            .help("Anthropic’s Claude receives your question and table details, including common values. Result rows stay on this Mac.")
                    }
                    Spacer(minLength: 0)
                    Button("Preview what’s sent") { showingPreview = true }.buttonStyle(.tonedLink)
                }
            }
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, Space.s)
        }
        .padding(.horizontal, Space.panel)
        .sheet(isPresented: $showingPreview) { DataRequestPreview(store: store, source: .chat) }
    }

    private func result(_ turn: DataChat.Turn) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(turn.question).font(.headline).fixedSize(horizontal: false, vertical: true)
            if let plan = turn.proposal, let table = plan.measures.first?.source {
                Text(plan.title).font(.title3.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                Text("All rows in \(table)").font(.callout).foregroundStyle(.secondary)
                if store.chat.onDevice, store.chatTable?.name == table {
                    Button("Run", systemImage: "play.fill") { store.runInChat(turn.id) }
                        .buttonStyle(.neutralAction).accessibilityIdentifier("database-chat-run")
                }
            } else if let answer = turn.answer {
                let clock = store.clock()
                DataTile(answer: answer, clock: clock) { store.open(answer); store.showsAnswer() }
                if let said = answer.takeaway(clock) { Text(said).fixedSize(horizontal: false, vertical: true) }
            } else if let problem = turn.problem {
                Text(problem).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                DataChatSteps(steps: turn.steps)
                if let answer = turn.answer {
                    Spacer(minLength: 0)
                    Button("Open as Query") {
                        if store.enforceAccess() { store.workspace.newQuery(answer.query.sql, generatedTitles: answer.query.columns.map(\.title)) }
                    }.buttonStyle(.tonedLink)
                }
            }
            .font(.callout)
        }
    }

    private var localStart: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Ask about this table").font(.headline)
            Text("Count rows, add up a column or find an average. You can group by one column.")
            Text("Apple Intelligence suggests a calculation for all rows. You decide whether to run it.")
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var suggestions: [String] {
        let questions = store.visibleSchema?.suggestions ?? []
        guard questions.isEmpty, let table = store.chatTable else { return questions }
        return [String(localized: "How many rows are in \(table.name)?")]
    }

    private var start: some View {
        let questions = store.chat.text.isEmpty && store.aiRestriction == nil ? suggestions : []
        return VStack(alignment: .leading, spacing: Space.s) {
            Text(questions.isEmpty ? "Ask about your tables" : "Try asking").font(.callout).foregroundStyle(.secondary)
            ForEach(questions, id: \.self) { question in
                Button {
                    guard store.chat.text.isEmpty, store.aiRestriction == nil, suggestions.contains(question) else { return }
                    store.chat.text = question
                    focused = true
                } label: {
                    Text(question).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: Control.height).contentShape(Rectangle())
                }
                .buttonStyle(.plain).hoverFill()
            }
        }
    }
}

private struct DataChatSteps: View {
    let steps: [DataChat.Step]

    private static func time(_ elapsed: Duration) -> String {
        if elapsed < .seconds(1) { return elapsed.formatted(.units(allowed: [.milliseconds], width: .narrow)) }
        return elapsed.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1)))
    }

    var body: some View {
        HStack(spacing: Space.xs) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                if index > 0 { Text(verbatim: "·").accessibilityHidden(true) }
                HStack(spacing: Space.xxs) {
                    Text(step.phase == .planning ? String(localized: "Plan") : String(localized: "Read"))
                        .accessibilityLabel(step.phase == .planning ? Text("Choose what to count") : Text("Read the database"))
                    if let elapsed = step.elapsed {
                        Text(Self.time(elapsed)).monospacedDigit()
                    } else { ProgressView().controlSize(.small) }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .foregroundStyle(.secondary).motion(Motion.snappy, value: steps)
    }
}

/// A link in the page's own tone.
struct TonedLinkStyle: ButtonStyle {
    @Environment(\.productTone) private var tone
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(tone.ink).opacity(configuration.isPressed ? 0.7 : isEnabled ? 1 : 0.4).contentShape(Rectangle())
    }
}
extension ButtonStyle where Self == TonedLinkStyle { static var tonedLink: TonedLinkStyle { .init() } }
