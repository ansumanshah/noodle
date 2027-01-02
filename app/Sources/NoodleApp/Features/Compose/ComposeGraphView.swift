import SwiftUI

/// Keep start order when the dependency diagram is too wide for the detail pane.
struct ComposeGraphView: View {
    let env: AppEnvironment
    let project: ComposeProjectInfo

    var body: some View {
        let graph = ComposeGraph(project.containers)
        ScrollView {
            ViewThatFits(in: .horizontal) {
                diagram(graph)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: ComposeMetrics.nodeWidth), spacing: Space.m, alignment: .topLeading)],
                          spacing: Space.m) {
                    ForEach(graph.columns.flatMap { $0 }) { service in
                        ServiceNode(env: env, project: project.name, service: service, showDependencies: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.page).padding(.vertical, Space.panel)
        }
        .compactScrollbars()
        .motion(Motion.standard, value: graph)
    }

    private func diagram(_ graph: ComposeGraph) -> some View {
        HStack(alignment: .top, spacing: ComposeMetrics.edgeRun) {
            ForEach(graph.columns.indices, id: \.self) { index in
                VStack(spacing: Space.m) {
                    ForEach(graph.columns[index]) { service in
                        ServiceNode(env: env, project: project.name, service: service, showDependencies: false)
                            .frame(width: ComposeMetrics.nodeWidth)
                            .anchorPreference(key: NodeBounds.self, value: .bounds) { [service.name: $0] }
                    }
                }
            }
        }
        .backgroundPreferenceValue(NodeBounds.self) { bounds in
            GeometryReader { geo in
                ForEach(graph.edges, id: \.self) { edge in
                    if let from = bounds[edge.from], let to = bounds[edge.to] {
                        EdgeLine(from: geo[from], to: geo[to]).stroke(Color.secondary.opacity(0.5), lineWidth: Control.ring)
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }
}

private struct NodeBounds: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// From a dependency's right edge to the dependent's left edge, ending in an arrow head.
private struct EdgeLine: Shape {
    let from: CGRect
    let to: CGRect

    func path(in rect: CGRect) -> Path {
        let start = CGPoint(x: from.maxX, y: from.midY), end = CGPoint(x: to.minX, y: to.midY)
        let bend = max(abs(end.x - start.x) / 2, ComposeMetrics.edgeRun / 2)
        var path = Path()
        path.move(to: start)
        path.addCurve(to: end, control1: CGPoint(x: start.x + bend, y: start.y), control2: CGPoint(x: end.x - bend, y: end.y))
        path.move(to: CGPoint(x: end.x - Space.xs, y: end.y - Space.xxs))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: end.x - Space.xs, y: end.y + Space.xxs))
        return path
    }
}

private struct ServiceNode: View {
    let env: AppEnvironment
    let project: String
    let service: ComposeGraph.Service
    let showDependencies: Bool

    var body: some View {
        let ids = service.containers.map(\.id)
        let pending = ids.compactMap { env.containers.pending[$0] }.first
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                StatusDot(color: dot)
                Text(service.name).font(.body.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                actions(ids).disabled(pending != nil)
            }
            Text(state(pending)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                .contentTransition(.opacity)
            Text(service.image).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if showDependencies, !service.dependencies.isEmpty {
                Text("Depends on \(service.dependencies.joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !service.publishedPorts.isEmpty {
                WrapRow(spacing: Space.s) {
                    ForEach(service.publishedPorts) { port in
                        if let asked = port.requestedPort {
                            Text("\(String(asked)) taken →").font(.caption).foregroundStyle(.secondary).fixedSize()
                        }
                        if let url = port.url, service.runningCount > 0 {
                            Link(destination: url) { Text(verbatim: ":\(port.publicPort ?? 0)") }.buttonStyle(.textLink).help("Open \(url.absoluteString)")
                        } else {
                            Text(verbatim: ":\(port.publicPort ?? 0)").foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.callout.monospacedDigit())
            }
            if !service.networks.isEmpty {
                WrapRow {
                    ForEach(service.networks, id: \.self) { network in
                        Label(ComposeGraph.shortNetwork(network, project: project), systemImage: "network")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            .help("Network \(network)")
                    }
                }
            }
        }
        .cardSurface(padding: Space.m, tinted: false)
        .overlay {
            if service.failed {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Status.error.opacity(0.6), lineWidth: Control.hairline)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.default, open)
        .accessibilityAction(named: "Show Container", open)
        .contextMenu { ContainerMenu(env: env, ids: ids) }
    }

    @ViewBuilder private func actions(_ ids: [String]) -> some View {
        HStack(spacing: ActionSlots.gap) {
            if service.runningCount > 0 {
                Button("Restart Service \(service.name)", systemImage: "arrow.trianglehead.2.clockwise") { perform(.restart, ids) }
                    .help("Restart \(service.name)").frame(width: ActionSlots.icon).foregroundStyle(.secondary)
            }
            if service.runningCount < service.containers.count {
                Button("Start Service \(service.name)", systemImage: "play.fill") { perform(.start, ids) }
                    .help("Start \(service.name)").frame(width: ActionSlots.icon).foregroundStyle(Status.runningInk)
            }
            if service.runningCount > 0 {
                Button("Stop Service \(service.name)", systemImage: "stop.fill") { perform(.stop, ids) }
                    .help("Stop \(service.name)").frame(width: ActionSlots.icon).foregroundStyle(Status.stoppedInk)
            }
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless).hoverFill()
    }

    private var dot: Color {
        service.failed ? Status.error : service.runningCount > 0 ? Status.running : Status.idle
    }

    private func state(_ pending: String?) -> String {
        if let pending { return pending + "…" }
        if service.containers.count > 1 { return String(localized: "\(service.runningCount) of \(service.containers.count) running") }
        return service.containers.first?.status ?? ""
    }

    private func perform(_ action: ContainersModel.Action, _ ids: [String]) {
        Task { await env.containers.perform(action, ids: ids) }
    }

    private func open() {
        if let id = service.containers.first?.id { env.nav.open(.container(id)) }
    }
}
