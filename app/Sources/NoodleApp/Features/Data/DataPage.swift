import NoodleData
import SwiftUI

enum DataMetrics {
    static let chartHeight: CGFloat = 250
    static let tileHeight: CGFloat = 136
    static let tileWidth: CGFloat = 240
    static let valueWidth: CGFloat = 72
    static let seenHeight: CGFloat = 220
    static let readingWidth: CGFloat = 520
    static let pageWidth: CGFloat = 900
}

/// Data: your own numbers as soon as you connect, then ask in plain words and change the answer by its words.
struct DataPage: View {
    @Bindable var store: DataStore
    @State private var connecting = false
    @State private var showsDetails = false
    @State private var showingPreview = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let problem = store.problem, recovery == nil { ErrorBanner(message: problem) { store.problem = nil } }
            if !store.isSaved {
                DataWelcome(store: store) { connecting = true }.transition(.opacity)
            } else if let schema = store.visibleSchema {
                content(schema).transition(.opacity)
            } else {
                if store.work == .connecting {
                    LoadingState(label: String(localized: "Reading the tables…")).transition(.opacity)
                } else if let recovery {
                    EmptyState(symbol: "shippingbox", title: store.title, message: recovery.localizedDescription,
                               action: (recovery == .inactive ? String(localized: "Show Container") : String(localized: "Connect Another Database"), false, store.recoverContainer),
                               secondary: (String(localized: "Try Again"), { Task { await store.open() } }))
                        .pageActions([PageAction(id: "disconnect-database-\(store.id)", title: "Disconnect", symbol: "eject", iconOnly: false) { store.disconnect() }])
                        .transition(.opacity)
                } else {
                    EmptyState(symbol: "exclamationmark.triangle", title: String(localized: "Not connected"),
                               message: String(localized: "Noodle could not open \(store.address?.description ?? store.title)."),
                               action: (String(localized: "Try Again"), false, { Task { await store.open() } }),
                               secondary: (String(localized: "Disconnect"), { store.disconnect() })).transition(.opacity)
                }
            }
        }
        .motion(Motion.standard, value: store.address?.text)
        .motion(Motion.standard, value: store.schema == nil)
        .motion(Motion.standard, value: store.problem)
        .sheet(isPresented: $connecting) { DataConnectSheet(store: store) }
        .sheet(isPresented: $store.asksForKey) { DataKeySheet(store: store) }
        .sheet(isPresented: $showingPreview) { DataRequestPreview(store: store, source: .ask) }
        .task { await store.open() }
    }

    private var recovery: DataContainerProblem? {
        store.isSaved && store.schema == nil && store.containerID != nil ? store.containerProblem : nil
    }

    private func content(_ schema: DataSchema) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                VStack(alignment: .leading, spacing: Space.m) { DataHeading(store: store, showsDetails: $showsDetails, showsOverview: true); ask }
                if let why = store.unanswered {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("Your data can't answer this").font(.title2.weight(.semibold))
                        Text(why).font(.title3).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: DataMetrics.readingWidth, alignment: .leading).transition(.opacity)
                } else if let plan = store.chosen ?? store.answer?.plan {
                    DataAnswerView(store: store, plan: plan, answer: store.chosen == nil ? store.answer : nil, schema: schema)
                        .id(store.round).opacity(store.work == .asking ? 0.35 : 1).transition(.opacity)
                    if let next = store.nextQuestion {
                        DataQuestionButton(question: next, followUp: true) {
                            guard store.nextQuestion == next else { return }
                            store.question = next
                            focused = true
                        }
                    }
                } else {
                    DataOverview(store: store) { question in
                        guard store.startingQuestions.contains(question) else { return }
                        store.question = question
                        focused = true
                    }.transition(.opacity)
                }
                footer
            }
            .frame(maxWidth: DataMetrics.pageWidth, alignment: .leading)
            .padding(Space.page)
            .frame(maxWidth: .infinity)
        }
        .motion(Motion.standard, value: store.round)
        .motion(Motion.standard, value: store.isAnswering)
        .motion(Motion.standard, value: store.unanswered)
        .motion(Motion.standard, value: store.work)
    }

    private var ask: some View {
        let restriction = store.aiRestriction
        return VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                TextField("", text: $store.question, prompt: Text("Ask about your data").foregroundStyle(.secondary))
                    .textFieldStyle(.plain).font(.title3).labelsHidden().accessibilityLabel("Ask about your data").focused($focused).onSubmit { store.ask() }
                    .padding(.leading, Space.s)
                if store.work == .asking || store.work == .counting { Button("Stop") { store.stop() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction) } else {
                    Button("Ask") { store.ask() }.buttonStyle(.primaryAction)
                        .disabled(store.demo || restriction != nil || store.question.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(Space.xs)
            .promptSurface(focused: focused)
            .contentShape(Rectangle()).onTapGesture { focused = true }
            if store.work == .asking {
                HStack(spacing: Space.s) { ProgressView().controlSize(.small); Text("Claude is choosing what to count…").foregroundStyle(.secondary) }
                    .padding(.leading, Space.s).transition(.opacity)
            } else if store.work != .counting {
                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                    if let restriction {
                        Text(restriction)
                    } else {
                        if store.demo { Text("Example question. Nothing is sent.") } else { Text("New questions go to Anthropic’s Claude") }
                        Spacer(minLength: 0)
                        Button("Preview what’s sent") { showingPreview = true }.buttonStyle(.tonedLink)
                    }
                }
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var footer: some View { if store.isSample || store.canWrite != false { safety } }
    private var safety: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: store.canWrite == false ? "lock" : "lock.open").imageScale(.small).accessibilityHidden(true)
            if store.isSample {
                Text("Made-up data, in the container \(DataSample.name)")
                Button("Connect Your Own…") { store.addAnother() }.buttonStyle(.textLink)
            } else { switch store.canWrite {
                case true?: Text("Noodle only reads, but this login could also change data.")
                case false?: EmptyView()
                case nil: Text("Noodle only reads. It cannot tell whether this login could change data.")
                } }
            if store.canWrite != false { Button("Make It Safer…") { showsDetails = true }.buttonStyle(.textLink) }
            Spacer(minLength: 0)
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

/// What the database shows before anyone asks. Built from the tables, without Claude. Every chart opens.
struct DataOverview: View {
    let store: DataStore
    let suggest: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            if !store.overview.isEmpty || store.isLooking {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: DataMetrics.tileWidth), spacing: Space.m, alignment: .top)], alignment: .leading, spacing: Space.m) {
                    ForEach(Array(store.overview.enumerated()), id: \.element.plan.title) { i, answer in
                        DataTile(answer: answer, clock: store.clock()) { store.open(answer) }.modifier(DataArrives(order: i * 2))
                    }
                }
                .motion(Motion.standard, value: store.overview.count)
            }
            let questions = store.startingQuestions
            if !questions.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("Try asking").font(.callout).foregroundStyle(.secondary)
                    ForEach(questions, id: \.self) { question in
                        Button { suggest(question) } label: { Text(question).font(.title3) }.buttonStyle(.plain).hoverFill()
                    }
                }
            }
        }
    }
}

/// One chart small enough to sit beside others.
struct DataTile: View {
    let answer: DataAnswer
    let clock: DataClock
    let action: () -> Void
    @Environment(\.productTone) private var tone
    @State private var hovered = false

    var body: some View {
        let incomplete = answer.rows.contains { $0.count < answer.query.columns.count }
        return Button(action: action) {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(answer.plan.title).font(.callout.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                if incomplete {
                    Text("Incomplete result").foregroundStyle(.secondary)
                } else if let series = DataSeries(answer, clock), let line = series.lines.first {
                    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                        Text(DataFormat.text(line.values[series.latest].map { .double($0) } ?? .null, series.kind)).font(.title.weight(.semibold).monospacedDigit())
                        if let change = series.change(line, at: series.latest) { DataChange(percent: change) }
                    }
                    DataPlot(series: series, colors: [tone.base], small: true, pointed: .constant(nil))
                } else if let main = answer.mainValue {
                    let top = answer.rows.first?[main].double ?? 0
                    VStack(spacing: Space.xxs) {
                        ForEach(answer.rows.indices.prefix(4), id: \.self) { i in
                            HStack(spacing: Space.s) {
                                Text(DataFormat.text(answer.rows[i][0], .group)).lineLimit(1).padding(.horizontal, Space.xs).padding(.vertical, Space.xxs)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(alignment: .leading) {
                                        GeometryReader { space in
                                            RoundedRectangle(cornerRadius: Space.xxs, style: .continuous).fill(tone.base.opacity(ChartStyle.bar))
                                                .frame(width: space.size.width * (top > 0 ? (answer.rows[i][main].double ?? 0) / top : 0))
                                        }
                                    }
                                Text(DataFormat.text(answer.rows[i][main], answer.query.columns[main].kind)).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading).frame(height: DataMetrics.tileHeight, alignment: .top)
            .cardSurface()
            .overlay { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(tone.border).opacity(hovered ? 1 : 0) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(incomplete).onHover { hovered = $0 }
    }
}

/// Before a database is connected: what an answer looks like, drawn by the same code from made-up data.
private struct DataWelcome: View {
    let store: DataStore
    let connect: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text("Ask your data").font(.largeTitle.weight(.semibold))
                    Text("Connect your app’s database and ask in plain words. Every answer says what it counted, and you can change the colored words. Noodle only reads.")
                        .font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: DataMetrics.readingWidth, alignment: .leading)
                    HStack(spacing: Control.gap) {
                        Button("Connect a Database…", action: connect).buttonStyle(.primaryAction)
                        Button("Try Sample Data") { store.trySample() }.buttonStyle(.neutralAction)
                        if store.opening == DataSample.name {
                            ProgressView().controlSize(.small)
                            Text(store.progress ?? String(localized: "Starting…")).font(.callout).foregroundStyle(.secondary).contentTransition(.opacity)
                            Button("Cancel") { store.stopOpening() }.buttonStyle(.textLink)
                        }
                    }
                    .disabled(store.demo).padding(.top, Space.xs)
                    .motion(Motion.standard, value: store.progress)
                    Text("Noodle uses Keychain to reopen saved databases, including sample connections.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !store.nearby.isEmpty { found.transition(.opacity) }
                if let answer = DataDemo.weekly {
                    VStack(alignment: .leading, spacing: Space.m) {
                        Text("An example, from a made-up habit app").font(.callout).foregroundStyle(.secondary)
                        DataAnswerView(store: DataDemo.store, plan: answer.plan, answer: answer, schema: DataDemo.schema).allowsHitTesting(false).accessibilityElement(children: .contain)
                            .cardSurface(padding: Space.page)
                    }
                }
            }
            .frame(maxWidth: DataMetrics.pageWidth, alignment: .leading)
            .padding(Space.page)
            .frame(maxWidth: .infinity)
        }
        .motion(Motion.standard, value: store.nearby)
        .motion(Motion.standard, value: store.opening)
        .motion(Motion.standard, value: store.choice?.names)
        .task {
            while !Task.isCancelled {
                await store.findNearby()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Databases that are already running: nothing to look up or paste.
    private var found: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Running in Noodle").font(.headline)
            ForEach(store.nearby) { database in
                HStack(spacing: Space.m) {
                    Image(systemName: "cylinder.split.1x2").foregroundStyle(.secondary).frame(width: Space.xl).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(database.name).font(.body.weight(.medium)).lineLimit(1)
                        Text(database.image).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if store.opening == database.id { ProgressView().controlSize(.small) }
                    Button("Connect") { store.connect(database) }.buttonStyle(.neutralAction).disabled(store.opening != nil).accessibilityLabel("Connect \(database.name)")
                }
                if let choice = store.choice, choice.id == database.id {
                    DataPlacesPicker(names: choice.names) { store.connect(database, database: $0) }.padding(.leading, Space.xl + Space.m).transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(padding: Space.page)
    }
}
