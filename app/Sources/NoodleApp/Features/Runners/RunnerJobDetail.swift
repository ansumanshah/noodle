import NoodleRunners
import SwiftUI

/// Each selection owns its log, so a late disk read cannot appear under another job.
struct RunnerJobDetail: View {
    let env: AppEnvironment
    let job: RunnerJobRecord
    @State private var log: String?
    @State private var showWorkflow = false

    var body: some View {
        if showWorkflow, let repo = GitHubRepo(job.repo), let url = repo.jobURL(job.url), let id = Int(url.lastPathComponent) {
            RunnerWorkflowLog(repo: repo, id: id) { showWorkflow = false }
        } else { local }
    }

    private var local: some View {
        VStack(alignment: .leading, spacing: Space.panel) {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.s) {
                    Text(job.name).font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: Space.xs)
                    if let url = GitHubRepo(job.repo)?.jobURL(job.url) {
                        Link("Open on GitHub", destination: url).font(.callout).fixedSize()
                    }
                }
                Text("\(job.repo) · \(job.kind == .macos ? "macOS" : "Linux") · \(job.conclusion ?? String(localized: "no result")) · \(RunnerRows.duration(job.seconds))")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                if let step = job.failedStep {
                    Text("Failed at: \(step)").foregroundStyle(Status.errorInk).textSelection(.enabled).lineLimit(3)
                }
                if !env.demo, GitHubRepo(job.repo)?.jobURL(job.url) != nil {
                    Button("Show GitHub steps and logs") { showWorkflow = true }.buttonStyle(.link)
                }
            }
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.s) {
                    Text("Local runner log").font(.headline)
                    Spacer(minLength: Space.xs)
                    Text(job.at, format: .dateTime.month().day().hour().minute()).font(.callout).foregroundStyle(.secondary)
                }
                RunnerLogView(text: log ?? String(localized: "Loading logs…"))
                Text("Showing up to the last 400 lines (32 KB).").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(Space.page)
        .task { await loadLog() }
    }

    private func loadLog() async {
        if env.demo {
            log = RunnerRepoList.demoLog(for: job)
            return
        }
        let store = RunnerStore(paths: env.paths)
        let tail = await Task.detached { [job] in store.logTail(for: job, maxBytes: 32 << 10) }.value
        guard !Task.isCancelled else { return }
        log = RunnerRows.logLines(tail)
    }
}

struct LiveRunnerLog: View {
    let env: AppEnvironment
    let runner: RunnerRows.Live
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Label("Live log", systemImage: "waveform").font(.headline)
            Text(runner.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            RunnerLogView(text: text.isEmpty ? String(localized: "Waiting for output…") : text, live: true)
        }
        .padding(Space.page)
        .task(id: env.sync.windowVisible) {
            if env.demo { text = "Starting lint\nChecking source files…"; return }
            guard env.sync.windowVisible else { return }
            let store = RunnerStore(paths: env.paths)
            let file = runner.id
            await poll(every: .seconds(1)) {
                let latest = await Task.detached { store.logTail(file: file, maxBytes: 64 << 10) }.value
                if !Task.isCancelled, let latest, latest != text { text = latest }
            }
        }
    }
}
