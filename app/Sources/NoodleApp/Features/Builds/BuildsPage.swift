import SwiftUI

struct BuildsPage: View {
    let env: AppEnvironment
    @State private var store = BuildsStore()
    @State private var expandedSteps: Set<Int> = []

    private var rows: [AppBuildRecord] {
        let query = env.nav.search
        return store.records.filter {
            ListFilter.matches(query, $0.title, $0.id, $0.status, buildStatusText($0.status))
        }
    }

    var body: some View {
        @Bindable var model = store
        VStack(spacing: 0) {
            if let error = store.error { ErrorBanner(message: error) { store.error = nil } }
            if !store.loaded {
                ProgressView("Loading build history").frame(maxWidth: .infinity, maxHeight: .infinity).transition(.swap)
            } else if store.records.isEmpty {
                EmptyState(symbol: "hammer", title: String(localized: "No builds yet"),
                           message: String(localized: "Build an image and Noodle records its steps, cache use and logs here."),
                           command: "docker --context noodle build -t app .")
                    .transition(.swap)
            } else if rows.isEmpty {
                EmptyState.search(env.nav.search).transition(.swap)
            } else {
                ListDetail(ids: rows.map(\.id), selection: $model.selectedID) {
                    ForEach(rows) { record in
                        HStack(spacing: Space.s) {
                            BuildStatusGlyph(status: record.status)
                            RowText(title: record.title, detail: buildStatusText(record.status))
                        }
                        .selectableRow(selected: model.selectedID == record.id) { model.selectedID = record.id }
                    }
                } detail: { buildDetail }.transition(.swap)
            }
        }
        .pageSummary(store.records.isEmpty ? nil : Fmt.count(store.records.count, "build"))
        .task { await store.refresh(demo: env.demo) }
        .task(id: store.selectedID) { expandedSteps = []; await store.inspect(demo: env.demo) }
        .pageActions([PageAction(id: "refresh-builds", title: "Refresh Builds", symbol: "arrow.clockwise",
                                 disabled: store.busy || store.loadingDetail) {
            Task {
                let previousID = store.selectedID
                await store.refresh(demo: env.demo)
                if store.selectedID == previousID { await store.inspect(demo: env.demo) }
            }
        }])
        .motion(Motion.standard, value: store.selectedID)
        .motion(Motion.standard, value: store.loaded)
    }

    @ViewBuilder private var buildDetail: some View {
        if store.loadingDetail {
            ProgressView("Loading build details")
        } else if let record = store.detail {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.panel) {
                    HStack(spacing: Space.s) {
                        BuildStatusGlyph(status: record.status)
                        DetailTitle(record.title)
                    }
                    Grid(alignment: .leading, horizontalSpacing: Space.m, verticalSpacing: Space.s) {
                        GridRow { Text("Status").foregroundStyle(.secondary); Text(buildStatusText(record.status)) }
                        GridRow { Text("ID").foregroundStyle(.secondary); Text(record.id).font(.callout.monospaced()).unhyphenated() }
                        GridRow { Text("Started").foregroundStyle(.secondary); Text(Fmt.moment(record.startedAt)) }
                        GridRow { Text("Finished").foregroundStyle(.secondary); Text(record.endedAt.map { Fmt.moment($0) } ?? String(localized: "In progress")) }
                        GridRow { Text("Duration").foregroundStyle(.secondary); Text("\(record.duration, format: .number.precision(.fractionLength(2))) s").monospacedDigit() }
                        GridRow { Text("Cache").foregroundStyle(.secondary); Text("\(record.cachedSteps) of \(record.totalSteps) steps cached") }
                        GridRow { Text("Context").foregroundStyle(.secondary); Text(Fmt.bytes(Int(record.contextSize))) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .box()
                    if let error = record.error { Text(error).foregroundStyle(Status.errorInk) }
                    if !store.steps.isEmpty {
                        Text("Steps").font(.headline)
                        ForEach(store.steps) { step in
                            DisclosureGroup(isExpanded: Binding(
                                get: { expandedSteps.contains(step.id) },
                                set: { if $0 { expandedSteps.insert(step.id) } else { expandedSteps.remove(step.id) } }
                            )) {
                                Text(step.output.joined(separator: "\n"))
                                    .font(.callout.monospaced()).unhyphenated().frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, Space.xxs)
                            } label: {
                                HStack {
                                    Text("#\(step.id) \(step.title.isEmpty ? String(localized: "Step") : step.title)").lineLimit(2)
                                    Spacer()
                                    Text([step.status, step.duration].compactMap { $0 }.joined(separator: " · "))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Text("Build log").font(.headline)
                    Text(record.log.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "No log was captured."))
                        .font(.callout.monospaced()).unhyphenated().frame(maxWidth: .infinity, alignment: .leading)
                        .box(padding: Space.m)
                }
                .textSelection(.enabled)
                .detailPadding()
            }
        } else {
            EmptyState(symbol: "hammer", title: String(localized: "Select a build"), message: "", compact: true)
        }
    }
}

/// The engine's status word as people read it. The glyph still matches the raw word.
private func buildStatusText(_ status: String) -> String {
    switch status {
    case "running": String(localized: "Running")
    case "success": String(localized: "Success")
    case "failed": String(localized: "Failed")
    case "cancelled": String(localized: "Cancelled")
    default: status.capitalized
    }
}

private struct BuildStatusGlyph: View {
    let status: String
    private var result: ResultGlyph.Result {
        let word = status.lowercased()
        return if word.contains("fail") || word.contains("error") { .failed } else if word.contains("success") || word.contains("complete") { .passed } else if word.contains("cancel") { .stopped } else { .running }
    }
    var body: some View { ResultGlyph(result: result).accessibilityHidden(true) }
}
