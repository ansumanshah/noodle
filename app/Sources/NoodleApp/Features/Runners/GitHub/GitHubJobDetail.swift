import SwiftUI
import NoodleRunners

/// Local history stays local until the person explicitly requests the GitHub log.
struct RunnerWorkflowLog: View {
    let repo: GitHubRepo
    let id: Int
    let close: () -> Void
    @State private var job: GitHubRunJob?
    @State private var problem: String?
    @State private var reader = GitHubRunsReader()

    var body: some View {
        if let job {
            GitHubJobDetail(repo: repo, job: job, visible: true, load: { [reader] in try await reader.log($0, job: $1) }, close: close)
        } else {
            VStack(spacing: Space.m) {
                if let problem { Text(problem) } else { ProgressView("Loading logs…") }
                Button("Back", action: close)
            }
            .task {
                do { job = try await reader.job(repo, id: id) } catch {
                    if !Task.isCancelled { problem = error.localizedDescription }
                }
            }
        }
    }
}

struct GitHubJobDetail: View {
    let repo: GitHubRepo
    let job: GitHubRunJob
    let visible: Bool
    let load: @Sendable (GitHubRepo, GitHubRunJob) async throws -> GitHubJobLog
    let close: () -> Void
    @State private var log: GitHubJobLog?
    @State private var problem: String?
    @State private var selected: Int?
    @State private var retry = 0
    @State private var jump = 0

    private struct Request: Equatable { let ready: Bool, retry: Int }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack {
                Button(action: close) { Label("Jobs", systemImage: "chevron.left") }.buttonStyle(.plain)
                Spacer()
                if let url = job.url { Link("Open on GitHub", destination: url).font(.callout) }
            }
            HStack {
                BuildGlyph(result: job.result)
                Text(job.name).font(.headline).lineLimit(2)
                Spacer()
                if let seconds = job.seconds { Text(RunnerRows.duration(seconds)).font(.callout).foregroundStyle(.secondary) }
            }
            if let name = job.failedStep {
                Button {
                    selected = job.steps.first { $0.result == .failed }?.id
                    jump += 1
                } label: {
                    Text("Failed at: \(name)").foregroundStyle(Status.errorInk).lineLimit(2)
                }
                .buttonStyle(.plain).disabled(log?.failure == nil)
            }
            if !job.steps.isEmpty { timeline }
            if let log {
                if log.isCut { Text("This log is long, so only its end is shown. Open GitHub for all of it.").font(.callout).foregroundStyle(.secondary) }
                RunnerLogView(text: log.text, jump: selected.flatMap { log.offsets[$0] } ?? log.failure, request: jump)
            } else if let problem {
                Text(problem).foregroundStyle(.secondary).textSelection(.enabled)
                Button("Retry") { retry += 1 }
            } else if job.result.isOver {
                ProgressView("Loading logs…").controlSize(.small)
            } else {
                Text("Steps update here. Open GitHub for live output until the job finishes.").foregroundStyle(.secondary)
            }
            if log == nil { Spacer() }
        }
        .padding(Space.page)
        .task(id: Request(ready: visible && job.result.isOver, retry: retry)) {
            guard visible, job.result.isOver, log == nil else { return }
            problem = nil
            do {
                let output = try await load(repo, job)
                guard !Task.isCancelled else { return }
                log = output
                selected = job.steps.first { $0.result == .failed && output.offsets[$0.id] != nil }?.id
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private var current: Int? {
        selected ?? job.steps.first { $0.result == .failed || $0.result == .running }?.id
    }

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: Space.xs) {
                    ForEach(job.steps) { step in
                        HStack(spacing: Space.xs) {
                            BuildGlyph(result: step.result)
                            Text(step.name).lineLimit(1).font(.callout)
                            if let start = step.start, let end = step.end {
                                Text(RunnerRows.duration(Int(end.timeIntervalSince(start))))
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .fixedSize()
                        .selectableRow(selected: current == step.id) { selected = step.id; jump += 1 }
                        .disabled(log?.offsets[step.id] == nil)
                        .id(step.id)
                    }
                }
            }
            .onChange(of: current, initial: true) { _, step in
                if let step { proxy.scrollTo(step, anchor: .center) }
            }
        }
    }
}
