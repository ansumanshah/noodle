import NoodleCore
import SwiftUI
import NoodleRunners

/// A runner keeps its selection when its log moves from live to history.
struct RunnerJobsPage: View {
    let env: AppEnvironment
    @State private var selectedID: String?

    private var list: RunnerRepoList { env.runnerRepos }
    private var live: [RunnerRows.Live] { RunnerRows.live(list.state, search: env.nav.search) }
    private var ids: [String] { live.map(\.id) + rows.map(RunnerRows.jobID) }
    private var rows: [RunnerJobRecord] { RunnerRows.jobs(list.state, search: env.nav.search) }
    private var selected: RunnerJobRecord? { rows.first { RunnerRows.jobID($0) == selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            if (list.state.history ?? []).isEmpty && list.state.running.isEmpty {
                EmptyState(symbol: "list.bullet.rectangle", title: String(localized: "No jobs yet"),
                           message: String(localized: "Jobs show up here once a workflow runs on this Mac. Push a commit to try it."))
            } else if ids.isEmpty {
                EmptyState.search(env.nav.search)
            } else {
                HSplitView {
                    ScrollView {
                        LazyVStack(spacing: Space.xxs) {
                            ForEach(live) { runner in
                                HStack(spacing: Space.s) {
                                    JobGlyph(job: nil, running: true)
                                    VStack(alignment: .leading, spacing: Space.xxs) {
                                        Text(runner.repo.isEmpty ? runner.name : runner.repo).lineLimit(1)
                                        Text("Live log").font(.callout).foregroundStyle(.secondary)
                                    }
                                }
                                .selectableRow(selected: selectedID == runner.id) { selectedID = runner.id }
                            }
                            ForEach(rows.map { (id: RunnerRows.jobID($0), job: $0) }, id: \.id) { id, job in
                                row(job).selectableRow(selected: selectedID == id) { selectedID = id }
                            }
                        }
                        .padding(Space.s)
                        .selectionKeys(ids, selection: $selectedID)
                    }
                    .frame(minWidth: BuildsPage.listMinWidth, idealWidth: RunnerJobMetrics.listWidth, maxWidth: RunnerJobMetrics.listMaxWidth)
                    detail.frame(minWidth: BuildsPage.detailMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .pageSummary(ids.isEmpty ? nil : Fmt.count(ids.count, "job"))
        .task { await poll(every: .seconds(3)) { list.reload(env: env) } }
        .onChange(of: ids, initial: true) { _, ids in
            if let target = list.requestedLog, ids.contains(target) { selectedID = target }
            if !ids.isEmpty { list.requestedLog = nil }
            if !ids.contains(where: { $0 == selectedID }) { selectedID = ids.first }
        }
        .motion(Motion.standard, value: selectedID)
    }

    private func row(_ job: RunnerJobRecord) -> some View {
        HStack(spacing: Space.s) {
            JobGlyph(job: RunnerLastJob(name: job.name, url: job.url, conclusion: job.conclusion, at: job.at), running: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.name).lineLimit(1)
                Text(job.repo).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: Space.xs)
            VStack(alignment: .trailing, spacing: 2) {
                Text(job.at, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                Text(RunnerRows.duration(job.seconds)).monospacedDigit()
            }
            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    @ViewBuilder private var detail: some View {
        if let runner = live.first(where: { $0.id == selectedID }) {
            LiveRunnerLog(env: env, runner: runner).id(runner.id)
        } else if let job = selected {
            RunnerJobDetail(env: env, job: job).id(RunnerRows.jobID(job))
        } else {
            EmptyState(symbol: "list.bullet.rectangle", title: String(localized: "Select a job"), message: "", compact: true)
        }
    }
}
