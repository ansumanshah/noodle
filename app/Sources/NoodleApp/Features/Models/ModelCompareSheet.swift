import NoodleModels
import SwiftUI

struct ModelCompareSheet: View {
    let store: ModelsPageStore
    let models: [LocalModel]
    let benchmarks: ModelBenchmarks
    let memory: UInt64
    @Environment(\.dismiss) private var dismiss
    @State private var left: String
    @State private var right: String
    @State private var prompt = ""
    @State private var running: String?
    @State private var trials: [String: ModelTrial] = [:]
    @State private var failure: String?
    @State private var task: Task<Void, Never>?

    init(store: ModelsPageStore, models: [LocalModel], benchmarks: ModelBenchmarks, memory: UInt64, preferred: String?) {
        self.store = store
        self.models = models
        self.benchmarks = benchmarks
        self.memory = memory
        let first = preferred ?? benchmarks.comparisonDefault(models)?.id ?? ""
        let second = benchmarks.comparisonDefault(models.filter { $0.id != first })
        _left = State(initialValue: first)
        _right = State(initialValue: second?.id ?? "")
    }

    private var pair: [LocalModel] {
        [left, right].compactMap { id in models.first { $0.id == id } }
    }

    private var unavailable: String? {
        if pair.count != 2 || !pair.allSatisfy(\.installed) { return String(localized: "Install both models to run a prompt.") }
        if !pair.allSatisfy({ ModelMemoryBudget.fit($0, totalMemory: memory, containerBytes: store.containerBytes) == .fits }) {
            return String(localized: "Both models must fit separately in the current memory budget.")
        }
        if store.status.phase != .stopped { return String(localized: "Stop the running model before comparing.") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.panel) {
            Text("Compare").font(.title2.bold())
            HStack(spacing: Space.panel) {
                picker("First model", id: $left, excluding: right)
                picker("Second model", id: $right, excluding: left)
            }
            .disabled(task != nil)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s) {
                    if task != nil || !trials.isEmpty {
                        HStack(alignment: .top, spacing: Space.panel) {
                            ForEach(pair) { model in
                                answer(model).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        Divider()
                    }
                    HStack(alignment: .top, spacing: Space.panel) {
                        ForEach(pair) { model in
                            evidence(model).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Text("Mac mini M4 · 16 GB. Coding allows one retry. Helper checks use different prompts. Process peaks exclude reclaimable mapped weights.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(height: Control.listPopover.height)
            TextField("Try the same prompt on both models", text: $prompt, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder).disabled(task != nil)
            if let failure { Text(verbatim: failure).foregroundStyle(Status.errorInk).lineLimit(3) }
            HStack(spacing: Space.m) {
                Text(unavailable ?? String(localized: "One at a time · 512 tokens each · no tools or chat history"))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if let task {
                    Button("Stop") { task.cancel() }
                        .buttonStyle(ControlButtonStyle(tint: Status.stopped)).keyboardShortcut(.cancelAction)
                } else {
                    Button("Done") { dismiss() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction)
                    Button("Run Both", action: run)
                        .buttonStyle(ControlButtonStyle(tint: Status.running))
                        .keyboardShortcut(.defaultAction)
                        .disabled(store.demo || store.busy || unavailable != nil || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(Space.page).frame(width: ModelsChrome.readingWidth)
        .interactiveDismissDisabled(task != nil)
        .onDisappear { task?.cancel() }
        .onChange(of: [left, right, prompt]) { trials.removeAll(); failure = nil }
        .motion(value: running)
    }

    private func picker(_ label: LocalizedStringKey, id: Binding<String>, excluding: String) -> some View {
        Picker(label, selection: id) {
            ForEach(models) { model in
                Text(verbatim: model.name).tag(model.id).disabled(model.id == excluding)
            }
        }
        .labelsHidden().frame(maxWidth: .infinity)
    }

    private func evidence(_ model: LocalModel) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(model.installed ? "On this Mac" : "Available").font(.headline)
            LabeledContent("On disk", value: ModelLibraryPolicy.size(model.bytes))
            if let fit = ModelLibraryPolicy.libraryFit(model, totalMemory: memory) {
                LabeledContent("Estimated memory", value: ModelLibraryPolicy.memory(fit))
            }
            if let record = store.speeds[model.id] {
                LabeledContent("Last chat") { Text("\(record.tokensPerSecond.formatted(.number.precision(.fractionLength(1)))) tok/s") }
            }
            Divider()
            if let result = benchmarks.reference(model) {
                let coding = benchmarks.coding(model)
                Text(coding.isEmpty ? "Helper checks" : "Coding tasks").fontWeight(.medium)
                ForEach(coding.isEmpty ? [result] : coding, id: \.self) { row in
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(verbatim: row.setup).foregroundStyle(.secondary)
                        if let first = row.firstPass {
                            Text(row.unitTested ? "Bug fixes · 2,048 tokens" : "Short repairs · 128 tokens")
                                .font(.caption).foregroundStyle(.secondary)
                            Text("\(row.score) solved · \(first) on the first try")
                        } else {
                            Text("\(row.score) passed")
                        }
                        Text("\(row.speed) · \(row.peakMB.formatted()) MB peak")
                    }
                }
            } else { Text("No M4 benchmark yet").foregroundStyle(.secondary) }
        }
        .font(.callout).monospacedDigit().cardSurface()
    }

    private func answer(_ model: LocalModel) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            if let trial = trials[model.id] {
                Text(verbatim: trial.summary).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Text(verbatim: trial.answer).font(.body.monospaced()).textSelection(.enabled)
            } else if running == model.id {
                HStack { ProgressView().controlSize(.small); Text("Running…") }
            }
        }
    }

    private func run() {
        trials.removeAll()
        failure = nil
        task = Task {
            defer { task = nil; running = nil }
            do {
                try await store.compare([left, right], prompt: prompt) { id, result in
                    running = id
                    trials[id] = result
                }
            } catch is CancellationError {
                failure = String(localized: "Comparison stopped.")
            } catch { failure = error.localizedDescription }
        }
    }
}
