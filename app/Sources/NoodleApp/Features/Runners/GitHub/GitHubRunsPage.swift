import NoodleRunners
import SwiftUI

/// Recent GitHub Actions runs of picked repos, newest first, on GitHub's machines, a company's or this Mac. Selecting one shows its jobs.
struct GitHubRunsPage: View {
    let store: GitHubRunsStore
    var search = ""
    var windowVisible = true
    @State private var selectedID: GitHubRun.ID?
    @State private var jobID: GitHubRunJob.ID?
    @State private var choosing = false

    private struct Watched: Equatable { let repos: [GitHubRepo], isVisible: Bool, isBusy: Bool }
    /// Not the whole run: how long it has run changes with every read, and would ask for the jobs again.
    private struct Followed: Equatable { let id: GitHubRun.ID?, result: BuildResult?, isVisible: Bool }

    private var rows: [GitHubRun] { (store.runs ?? []).filter { run in [run.repo.id, run.workflow, run.title, run.branch].contains { ListFilter.matches(search, $0) } } }
    private var selected: GitHubRun? { rows.first { $0.id == selectedID } }
    private var isBusy: Bool { store.runs?.contains { !$0.result.isOver } == true }

    var body: some View {
        VStack(spacing: 0) {
            if store.repos.isEmpty {
                EmptyState(symbol: Route.githubRuns.symbol, title: String(localized: "Follow your team's runs"),
                           message: String(localized: "Pick repos to see their GitHub Actions runs here, wherever they ran. Noodle only reads: it starts and changes nothing."),
                           action: (String(localized: "Choose Repos…"), store.demo, { choosing = true }))
            } else {
                if let problem = store.problem { ServiceTrouble(problem: problem).transition(.opacity) }
                if let runs = store.runs {
                    if runs.isEmpty {
                        EmptyState(symbol: Route.githubRuns.symbol, title: String(localized: "No runs yet"), message: String(localized: "Runs show up here once a workflow has run."))
                    } else if rows.isEmpty { EmptyState.search(search) } else { list }
                } else if store.problem == nil { LoadingState(label: String(localized: "Loading…")) } else { Spacer(minLength: 0) }
            }
        }
        .pageSummary(store.repos.isEmpty ? nil : [Fmt.count(store.repos.count, "repo"), store.runs.map { Fmt.count($0.count, "run") }].compactMap(\.self).joined(separator: " · "))
        .pageActions(store.repos.isEmpty ? [] : [PageAction(id: "choose-github-repos", title: "Choose Repos", symbol: "plus", disabled: store.demo) { choosing = true }])
        .sheet(isPresented: $choosing) { GitHubReposSheet(store: store) }
        // Runs under way are followed closely. An unchanged list costs nothing of GitHub's hourly limit.
        .task(id: Watched(repos: store.repos, isVisible: windowVisible, isBusy: isBusy)) {
            if !store.demo, windowVisible, !store.repos.isEmpty { await poll(every: .seconds(isBusy ? 10 : 30)) { await store.refresh() } }
        }
        .task(id: Followed(id: selected?.id, result: selected?.result, isVisible: windowVisible)) { await followJobs() }
        .onChange(of: rows.first?.id, initial: true) { if selected == nil { selectedID = $1 } }
        .onChange(of: selectedID) { jobID = nil }
        .motion(Motion.standard, value: selectedID)
        .motion(Motion.standard, value: store.runs)
        .motion(Motion.standard, value: store.problem)
    }

    private var list: some View {
        HSplitView {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rows) { run in
                        BuildRow(result: run.result, title: run.title.isEmpty ? run.workflow : run.title, subtitle: "\(run.repo.name) · \(run.workflow)", started: run.started, seconds: run.seconds, cut: .tail)
                            .selectableRow(selected: selectedID == run.id) { selectedID = run.id }
                    }
                }
                .padding(Space.s)
                .selectionKeys(rows.map(\.id), selection: $selectedID)
            }
            .frame(minWidth: BuildsPage.listMinWidth, idealWidth: RunnerJobMetrics.listWidth, maxWidth: RunnerJobMetrics.listMaxWidth)
            detail.frame(minWidth: BuildsPage.detailMinWidth, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var detail: some View {
        if let run = selected, let jobs = store.jobs, jobs.id == run.id, let job = jobs.jobs.first(where: { $0.id == jobID }) {
            GitHubJobDetail(repo: run.repo, job: job, visible: windowVisible, load: store.outside.log) { jobID = nil }
                .id("\(run.id)/\(job.id)")
        } else if let run = selected {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.panel) {
                    HStack(spacing: Space.s) {
                        Text(run.title.isEmpty ? run.workflow : run.title).font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if let url = run.url { Link("Open on GitHub", destination: url).font(.callout) }
                    }
                    Text(verbatim: "\(run.repo.id) · \(run.workflow) #\(run.number) · \(run.branch) · \(run.result.word)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    Text("Jobs").font(.headline)
                    if let known = store.jobs, known.id == run.id {
                        if let problem = known.problem { Text(problem).foregroundStyle(Status.warningInk).textSelection(.enabled) }
                        VStack(alignment: .leading, spacing: Space.s) { ForEach(known.jobs, content: job) }
                    } else { Text("Loading…").foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.page)
            }
        } else {
            EmptyState(symbol: Route.githubRuns.symbol, title: String(localized: "Select a run"), message: "", compact: true)
        }
    }

    private func job(_ job: GitHubRunJob) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            BuildGlyph(result: job.result)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.name).lineLimit(1).truncationMode(.middle)
                if let step = job.failedStep { Text("Failed at: \(step)").font(.callout).foregroundStyle(Status.errorInk).textSelection(.enabled) }
            }
            Spacer(minLength: Space.xs)
            if let seconds = job.seconds { Text(RunnerRows.duration(seconds)).font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize() }
            Text("Logs").font(.callout).foregroundStyle(.secondary).fixedSize()
        }
        .selectableRow(selected: false) { jobID = job.id }
    }

    private func followJobs() async {
        guard let run = selected, windowVisible, !store.demo else { return }
        await store.loadJobs(run)
        if !run.result.isOver { await poll(every: .seconds(10), runFirst: false) { await store.loadJobs(run) } }
    }
}

extension BuildResult { var isOver: Bool { self != .waiting && self != .running } }
