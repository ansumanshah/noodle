import NoodleRunners
import SwiftUI

/// Each selection owns its log, so a late disk read cannot appear under another job.
struct RunnerJobDetail: View {
    let env: AppEnvironment
    let job: RunnerJobRecord
    @State private var log: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.panel) {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.s) {
                    Text(job.name).font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: Space.xs)
                    if let url = GitHubRepo(job.repo)?.jobURL(job.url) {
                        Link("Open on GitHub", destination: url).font(.callout).fixedSize()
                    }
                }
                Text("\(job.repo) · \(job.kind == .macos ? "macOS" : "Linux") · \(job.conclusion ?? "no result") · \(RunnerRows.duration(job.seconds))")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                if let step = job.failedStep {
                    Text("Failed at: \(step)").foregroundStyle(Status.errorInk).textSelection(.enabled).lineLimit(3)
                }
            }
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.s) {
                    Text("Local runner log").font(.headline)
                    Spacer(minLength: Space.xs)
                    Text(job.at, format: .dateTime.month().day().hour().minute()).font(.callout).foregroundStyle(.secondary)
                }
                ScrollView {
                    Text(verbatim: log ?? String(localized: "Loading logs…"))
                        .font(.callout.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .box(padding: Space.m)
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
