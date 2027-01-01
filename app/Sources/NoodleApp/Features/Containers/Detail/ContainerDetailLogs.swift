import SwiftUI

struct LogsTab: View {
    let env: AppEnvironment
    let sources: [(id: String, label: String?)]
    /// Restarts the stream when the containers or their states change.
    let key: String
    /// Service names in a merged log, in colour order. Empty for one container.
    private let services: [String]
    @State private var model = LogsModel()
    @State private var sideBySide: Bool
    @AppStorage("logFontSize") private var fontSize = 12.0
    @AppStorage("logTimestamps") private var showTimes = true
    @FocusState private var findFocused: Bool

    init(env: AppEnvironment, container: ContainerSummary) {
        self.env = env; sources = [(container.id, nil)]; key = "\(container.id)-\(container.state)"
        services = []; _sideBySide = State(initialValue: false)
    }

    /// A project's containers merged into one log.
    init(env: AppEnvironment, project: ComposeProjectInfo, sideBySide: Bool = false) {
        self.env = env
        // A scaled service has several containers, so those are told apart by container name.
        let counts = Dictionary(grouping: project.containers, by: { $0.service ?? $0.name }).mapValues(\.count)
        sources = project.containers.map { c in
            let service = c.service ?? c.name
            return (c.id, counts[service] == 1 ? service : c.name)
        }
        services = sources.compactMap(\.label).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        key = project.containers.map { "\($0.id)-\($0.state)" }.joined(separator: ",")
        _sideBySide = State(initialValue: sideBySide)
    }

    private var levelTitle: String {
        switch model.minLevel {
        case nil: String(localized: "All Levels")
        case .info?: String(localized: "Info and Up")
        case .warn?: String(localized: "Warnings and Up")
        default: String(localized: "Errors Only")
        }
    }

    var body: some View {
        @Bindable var m = model
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    SearchField(prompt: String(localized: "Filter logs"), text: $m.query, focus: $findFocused)
                    MenuPicker(title: String(localized: "Level"), value: levelTitle, selection: $m.minLevel) {
                        Text("All Levels").tag(LogLevel?.none)
                        Text("Info and Up").tag(LogLevel?.some(.info))
                        Text("Warnings and Up").tag(LogLevel?.some(.warn))
                        Text("Errors Only").tag(LogLevel?.some(.error))
                    }
                }
                if services.count > 1 { serviceBar }
                HStack {
                    Text("\(model.visible.count) of \(model.total) lines").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        .contentTransition(.numericText())
                    Spacer()
                    Button(m.paused ? "Resume" : "Pause", systemImage: m.paused ? "play.circle.fill" : "pause") { m.paused.toggle() }
                        .labelStyle(.iconOnly).buttonStyle(.iconAction)
                        .help(m.paused ? "Show the lines that arrived while paused" : "Hold new output")
                        .accessibilityAddTraits(m.paused ? .isSelected : [])
                    Button("Follow", systemImage: m.follow ? "arrow.down.to.line.circle.fill" : "arrow.down.to.line") { m.follow.toggle() }
                        .labelStyle(.iconOnly).buttonStyle(.iconAction).help("Follow new output")
                        .accessibilityValue(m.follow ? "On" : "Off").accessibilityAddTraits(m.follow ? .isSelected : [])
                    Button("Copy All", systemImage: "doc.on.doc") {
                        copyToPasteboard(model.plainText)
                    }.buttonStyle(.neutralAction).help("Copy all visible lines (respects the filter). Select lines to copy part of it with Command-C.")
                        .disabled(model.visible.isEmpty)
                    Button("Clear", systemImage: "trash") { model.clear() }.labelStyle(.iconOnly).buttonStyle(.iconAction).help("Clear")
                }
            }
            .padding(.horizontal, Space.m).padding(.vertical, Space.s)
            Divider()
            logBody
        }
        .background { Button("Find") { findFocused = true }.keyboardShortcut("f", modifiers: [.command, .option]).hidden() }
        .task(id: "\(key)-\(env.connection.isUp)-\(env.sync.windowVisible)") {
            // A hidden window streams nothing; showing it again reloads the tail.
            if env.connection.isUp && env.sync.windowVisible { await model.run(sources: sources, service: env.service) }
        }
    }

    /// One switch per service in its colour, and the layout choice.
    private var serviceBar: some View {
        HStack(spacing: Space.s) {
            ScrollView(.horizontal) {
                HStack(spacing: Space.xs) {
                    ForEach(services, id: \.self) { service in
                        let shown = !model.hidden.contains(service)
                        Button {
                            if shown { model.hidden.insert(service) } else { model.hidden.remove(service) }
                        } label: {
                            HStack(spacing: Space.xs) {
                                Circle().fill(shown ? ServicePalette.color(service, in: services) : .secondary.opacity(0.3))
                                    .frame(width: Tile.dot, height: Tile.dot)
                                Text(service).font(.callout).foregroundStyle(shown ? .primary : .secondary)
                            }
                            .padding(.horizontal, Space.s).frame(height: Control.chipHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).hoverFill(outset: 0)
                        .help(shown ? "Hide \(service)" : "Show \(service)")
                        .accessibilityAddTraits(shown ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.never)
            FilterChips(items: [false, true], selection: $sideBySide) {
                $0 ? String(localized: "Side by Side") : String(localized: "Interleaved")
            }
            .fixedSize()
        }
        .motion(Motion.snappy, value: model.hidden)
    }

    @ViewBuilder private var logBody: some View {
        if let f = model.failure, model.total == 0 {
            EmptyState(symbol: "exclamationmark.triangle.fill", title: String(localized: "Couldn’t read logs"), message: f, compact: true)
        } else if model.total == 0 && !env.connection.isUp {
            EmptyState(
                symbol: "text.alignleft", title: String(localized: "Waiting for Noodle"),
                message: String(localized: "Logs resume when the engine reconnects."), compact: true)
        } else if model.total == 0 {
            if model.streaming {
                EmptyState(
                    symbol: "text.alignleft", title: String(localized: "No output yet"),
                    message: String(localized: "New lines appear here as the container writes them."), compact: true)
            } else { LoadingState(label: String(localized: "Loading logs…")) }
        } else if sideBySide, services.count > 1 {
            columns
        } else if model.visible.isEmpty {
            EmptyState.search(model.query.isEmpty ? String(localized: "this level") : model.query)
        } else {
            LogScroll(entries: model.visible, follow: model.follow) { e in
                LogLine(entry: e, query: model.query, size: fontSize, showTime: showTimes, services: services)
            }
        }
    }

    /// One scrolling column per service that is switched on; they share the width, down to a readable minimum.
    private var columns: some View {
        let shown = services.filter { !model.hidden.contains($0) }
        let lines = Dictionary(grouping: model.visible) { $0.source ?? "" }
        return GeometryReader { geo in
            let width = max(LogColumn.minWidth, geo.size.width / CGFloat(max(shown.count, 1)))
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(shown, id: \.self) { service in
                        VStack(spacing: 0) {
                            HStack(spacing: Space.xs) {
                                Circle().fill(ServicePalette.color(service, in: services)).frame(width: Tile.dot, height: Tile.dot)
                                    .accessibilityHidden(true)
                                Text(service).font(.callout.weight(.semibold)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, Space.panel).frame(minHeight: RowSize.height)
                            Divider()
                            LogScroll(entries: lines[service] ?? [], follow: model.follow) { e in
                                LogLine(entry: e, query: model.query, size: fontSize, showTime: false)
                            }
                        }
                        .frame(width: width, height: geo.size.height)
                        .overlay(alignment: .trailing) { Divider() }
                    }
                }
            }
        }
        .motion(Motion.standard, value: shown)
    }
}

/// Lines in one scroller that keeps to the newest while following.
struct LogScroll<Line: View>: View {
    let entries: [LogEntry]
    let follow: Bool
    @ViewBuilder let line: (LogEntry) -> Line

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { e in line(e).id(e.id) }
                }
                .padding(.vertical, Space.xs)
                .textSelection(.enabled)
            }
            .compactScrollbars()
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: entries.last?.id) { _, last in
                if follow, let last { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onAppear { if let last = entries.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
        }
    }
}

struct LogLine: View, Equatable {
    let entry: LogEntry
    let query: String
    let size: Double
    let showTime: Bool
    /// Set in a merged log, to name each line's service in its colour.
    var services: [String] = []

    nonisolated private static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if showTime {
                Text(entry.time.map { Self.time.string(from: $0) } ?? "        ")
                    .foregroundStyle(.tertiary)
            }
            if let source = entry.source, !services.isEmpty {
                Text(source).foregroundStyle(ServicePalette.color(source, in: services)).lineLimit(1)
            }
            Text(attributed).foregroundStyle(color).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: size, design: .monospaced)).unhyphenated()
        .padding(.horizontal, Space.panel).padding(.vertical, 1)
        .background(entry.level == .error ? Status.error.opacity(0.07) : .clear)
    }

    private var color: Color {
        switch entry.level {
        case .error: Status.errorInk
        case .warn: Status.warningInk
        case .debug: .secondary
        case .info: .primary
        }
    }
    private var attributed: AttributedString {
        var a = AttributedString(entry.text)
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            var from = a.startIndex
            while let r = a[from...].range(of: q, options: .caseInsensitive) {
                a[r].backgroundColor = .yellow.opacity(0.45)
                a[r].foregroundColor = .black
                from = r.upperBound
            }
        }
        return a
    }
}
