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
                ListDetail(ids: ids, selection: $selectedID) {
                    RunnerJobList(live: live, done: rows, selectedID: $selectedID)
                } detail: { detail }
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

/// Live runners, then finished jobs. One `ForEach`: a job keeps its ID when it ends, and a lazy stack with a second
/// `ForEach` for finished jobs went on showing its live row.
struct RunnerJobList: View {
    let live: [RunnerRows.Live]
    let done: [RunnerJobRecord]
    @Binding var selectedID: String?

    private enum Row: Identifiable {
        case live(RunnerRows.Live), done(RunnerJobRecord)

        var id: String {
            switch self {
            case .live(let runner): runner.id
            case .done(let job): RunnerRows.jobID(job)
            }
        }
    }

    private var rows: [Row] { live.map(Row.live) + done.map(Row.done) }

    var body: some View {
        ForEach(rows) { item in
            Group {
                switch item {
                case .live(let runner): liveRow(runner)
                case .done(let job): row(job)
                }
            }
            .selectableRow(selected: selectedID == item.id) { selectedID = item.id }
        }
    }

    private func liveRow(_ runner: RunnerRows.Live) -> some View {
        HStack(spacing: Space.s) {
            JobGlyph(job: nil, running: true)
            RowText(title: runner.repo.isEmpty ? runner.name : runner.repo, detail: String(localized: "Live log"))
        }
    }

    private func row(_ job: RunnerJobRecord) -> some View {
        HStack(spacing: Space.s) {
            JobGlyph(job: RunnerLastJob(name: job.name, url: job.url, conclusion: job.conclusion, at: job.at), running: false)
            RowText(title: job.name, detail: job.repo)
            Spacer(minLength: Space.xs)
            VStack(alignment: .trailing, spacing: 2) {
                Text(job.at, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                Text(RunnerRows.duration(job.seconds)).monospacedDigit()
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize()
        }
    }
}
