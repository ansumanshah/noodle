import NoodleRunners
import SwiftUI

/// Which repos the page follows: picked from the ones on github.com, or typed for any other GitHub server.
struct GitHubReposSheet: View {
    let store: GitHubRunsStore
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [GitHubRepo]?
    @State private var picked: Set<GitHubRepo> = []
    @State private var query = ""
    @State private var problem: String?
    @State private var job: Task<Void, Never>?

    private var shown: [GitHubRepo] {
        let known = store.repos + (choices ?? []).filter { !store.repos.contains($0) }
        return known.filter { ListFilter.matches(query, $0.id) }
    }
    /// A whole name that is not in the list.
    private var typed: GitHubRepo? { GitHubRepo(query).flatMap { shown.contains($0) ? nil : $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Choose Repos").font(.title3.weight(.semibold))
            TextField("Repo", text: $query, prompt: Text("Search, or type owner/repo or github.example.com/owner/repo"))
                .textFieldStyle(.roundedBorder).labelsHidden()
            List {
                if let typed { row(typed) }
                ForEach(shown, content: row)
            }
            .listStyle(.bordered).frame(height: 240)
            .overlay { if choices == nil { ProgressView().controlSize(.small) } }
            if let problem { Text(problem).font(.callout).foregroundStyle(Status.warningInk).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: Control.gap) {
                if job != nil { ProgressView().controlSize(.small); Text("Reading the runs…").font(.callout).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                Button("Cancel") { job?.cancel(); dismiss() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(.primaryAction).keyboardShortcut(.defaultAction).disabled(job != nil || picked == Set(store.repos))
            }
        }
        .padding(Space.page).frame(width: ToolServerMetrics.sheetWidth)
        .onAppear { picked = Set(store.repos) }
        .task { do { choices = try await store.outside.repos() } catch { choices = []; if !(error is CancellationError) { problem = error.localizedDescription } } }
        .motion(Motion.standard, value: problem)
        .motion(Motion.standard, value: job == nil)
    }

    private func row(_ repo: GitHubRepo) -> some View {
        Toggle(repo.id, isOn: Binding { picked.contains(repo) } set: { if $0 { picked.insert(repo) } else { picked.remove(repo) } }).toggleStyle(.checkbox)
    }

    private func save() {
        problem = nil
        job = Task {
            do {
                try await store.follow(picked)
                dismiss()
            } catch { if !(error is CancellationError) { problem = error.localizedDescription } }
            job = nil
        }
    }
}
