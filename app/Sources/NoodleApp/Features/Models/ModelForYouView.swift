import NoodleModels
import SwiftUI

struct ModelForYouView: View {
    let store: ModelsPageStore
    let models: [LocalModel]
    let memory: UInt64
    let benchmarks: ModelBenchmarks
    let selectModel: (LocalModel) -> Void
    @State private var goal = ModelGoal.coding
    @State private var comparing = false
    @State private var optimizing = false

    var body: some View {
        let choices = ModelRecommendation.choices(models)
        let pick = ModelRecommendation.pick(choices, goal: goal, memory: .init(total: memory, containers: store.containerBytes),
                                             benchmarks: benchmarks, speeds: store.speeds)
        if !choices.isEmpty {
            VStack(alignment: .leading, spacing: Space.m) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.l) {
                        heading
                        goals.fixedSize()
                        Spacer()
                        compare
                    }
                    VStack(alignment: .leading, spacing: Space.s) {
                        HStack { heading; Spacer(); compare }
                        goals
                    }
                }
                if let pick {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Space.m) {
                            description(pick).fixedSize()
                            Spacer()
                            action(pick)
                        }
                        VStack(alignment: .leading, spacing: Space.s) {
                            description(pick)
                            action(pick)
                        }
                    }
                    .sheet(isPresented: $optimizing) {
                        ModelOptimizeSheet(store: store, plan: pick, selectModel: selectModel)
                    }
                } else if goal == .coding {
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text("No coding pick yet").font(.headline)
                        Text("Each fix gets 2,048 tokens per attempt. A model must fit and solve 5 of 6 fixes, including 4 on the first try.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("No chat model fits the current memory budget.").foregroundStyle(.secondary)
                }
            }
            .cardSurface()
            .onAppear {
                if store.demo && DemoFlags.has("--demo-models=library") { goal = .everyday }
            }
            .motion(value: goal)
            .sheet(isPresented: $comparing) {
                ModelCompareSheet(store: store, models: choices, benchmarks: benchmarks, memory: memory,
                                  preferred: pick?.model.id)
            }
        }
    }

    private var heading: some View {
        Text("For You").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
    }

    private var goals: some View {
        Picker("Optimize for", selection: $goal) {
            ForEach(ModelGoal.allCases) { goal in Text(goal.title).tag(goal) }
        }
        .pickerStyle(.segmented).labelsHidden()
        .accessibilityIdentifier("models-goal")
    }

    private var compare: some View {
        Button("Compare", systemImage: "rectangle.split.2x1") { comparing = true }
            .buttonStyle(.neutralAction)
            .disabled(ModelRecommendation.choices(models).count < 2)
            .accessibilityIdentifier("models-compare")
    }

    private func description(_ pick: ModelRecommendation) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(verbatim: pick.model.name).font(.headline)
            Text(verbatim: pick.detail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            if goal == .coding, let result = pick.reference {
                Text("\(result.setup) · \(result.speed) · 2,048 tokens")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func action(_ pick: ModelRecommendation) -> some View {
        if pick.model.installed {
            Button("Auto Optimize", systemImage: "slider.horizontal.3") { optimizing = true }
                .buttonStyle(.primaryAction).disabled(store.busy)
                .accessibilityIdentifier("models-optimize")
        } else {
            ModelDownloadButton(model: pick.model, symbol: "arrow.down.circle") {
                Task { await store.perform(.download(pick.model.id)) }
            }
            .buttonStyle(.neutralAction).disabled(store.busy)
        }
    }
}

struct ModelOptimizeSheet: View {
    let store: ModelsPageStore
    let plan: ModelRecommendation
    let selectModel: (LocalModel) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var applying = false

    var body: some View {
        let conflict = store.status.phase != .stopped && store.status.model != plan.model.id
        VStack(alignment: .leading, spacing: Space.panel) {
            Text("Auto Optimize").font(.title2.bold())
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(verbatim: plan.model.name).font(.headline)
                Text(verbatim: plan.detail).foregroundStyle(.secondary)
            }
            VStack(spacing: Space.s) {
                LabeledContent("Goal") { Text(plan.goal.title) }
                LabeledContent("Format", value: plan.model.backend == .mlx ? "MLX" : "GGUF")
                LabeledContent("Estimated memory", value: String(format: "%.1f GB", Double(plan.estimate) / 1e9))
                if let history = plan.settings.contextLength {
                    LabeledContent("Chat history") { Text("\(history) tokens") }
                }
                if let limit = plan.settings.maxTokens {
                    LabeledContent("Reply limit") { Text("\(limit) tokens") }
                }
                if let temperature = plan.settings.temperature {
                    LabeledContent("Temperature", value: temperature.formatted())
                }
                if plan.settings.thinking == true {
                    LabeledContent("Thinking and tools") { Text("Thinking on, tools off") }
                } else {
                    LabeledContent("Thinking and tools") { Text("Off") }
                }
            }
            .monospacedDigit().cardSurface()
            Text("Noodle chooses the engine and cache at launch. Chat history limits what gets sent with each message. You can change these settings in Chat.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if conflict { Text("Stop the running model first.").foregroundStyle(Status.warningInk) }
            HStack {
                Spacer()
                if applying { ProgressView().controlSize(.small).accessibilityLabel("Starting model") }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(applying)
                Button("Start New Chat") {
                    applying = true
                    Task {
                        let ready = await store.apply(plan)
                        applying = false
                        dismiss()
                        if ready { selectModel(plan.model) }
                    }
                }
                .buttonStyle(ControlButtonStyle(tint: Status.running))
                .keyboardShortcut(.defaultAction).disabled(store.busy || conflict || store.status.phase == .starting || applying || store.demo)
            }
        }
        .interactiveDismissDisabled(applying)
        .padding(Space.page).frame(width: Control.listPopover.width)
    }
}
