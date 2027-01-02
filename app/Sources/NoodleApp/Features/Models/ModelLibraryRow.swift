import NoodleCore
import SwiftUI
import NoodleModels

extension ModelMemoryFit {
    var label: LocalizedStringKey {
        switch self {
        case .good: "Runs well"
        case .tight: "Tight on memory"
        case .tooBig: "Too big for this Mac"
        }
    }
}

struct ModelLibraryRow: View {
    let model: LocalModel
    let status: LocalModelStatus
    let activity: ModelsPageStore.Activity?
    let progress: LocalModelPullProgress?
    let busy: Bool
    let selected: Bool
    let compact: Bool
    var fit: ModelFit?
    /// Measured on this Mac; replaces the estimate.
    var measured: Double?
    /// Set for a model that does not fit this Mac, shown where the fit is.
    var fitReason: String?
    /// The memory budget verdict: always when too big, otherwise while containers hold memory.
    var budgetLabel: String?
    var remove: () -> Void = {}
    let select: () -> Void
    let perform: (ModelsPageStore.Command) -> Void
    @State private var hovering = false

    private var state: ModelLibraryPolicy.State {
        ModelLibraryPolicy.state(model: model, status: status, activity: activity, progress: progress)
    }

    /// Plain words only; the runtime and file format live under More options in the detail card.
    private var subtitle: String {
        if let external = ExternalModelText.subtitle(model, running: state == .running) { return external }
        if state == .running { return String(localized: "Running") }
        if model.installed { return model.downloadable ? String(localized: "On this Mac") : String(localized: "Imported") }
        return model.downloadable ? String(localized: "Ready to download") : String(localized: "Import needed")
    }

    /// Chat models need no label; the others are served as API only.
    private var kindLabel: String? {
        switch model.kind {
        case .chat: nil
        case .embeddings: String(localized: "Embeddings")
        case .speechToText: String(localized: "Speech to text")
        case .textToSpeech: String(localized: "Text to speech")
        case .imageGeneration: String(localized: "Image generation")
        case .videoGeneration: String(localized: "Video generation")
        }
    }

    /// "Ready to download · Big model · 1-bit · slower"; compact rows fold size, memory and speed in.
    private var statusLine: Text {
        var parts = [subtitle]
        if compact {
            parts.append(ModelLibraryPolicy.size(model.bytes))
            if let fit { parts.append(String(localized: "needs \(ModelLibraryPolicy.memory(fit))")) }
            if let speedText { parts.append(speedText) }
        }
        if let kindLabel { parts.append(kindLabel) }
        if state == .available, let license = model.license { parts.append(license.label) }
        if let note = ModelLibraryPolicy.notes[model.id] { parts.append(note) }
        if let reason = model.unsupported { parts.append(reason) } else if let fitReason { parts.append(fitReason) } else if let budgetLabel { parts.append(budgetLabel) }
        return Text(parts.joined(separator: " · "))
    }

    private var speedText: String? {
        if model.unsupported != nil { return nil }
        if let measured { return String(localized: "\(measured.formatted(.number.precision(.fractionLength(0)))) tok/s") }
        return fit?.wordsPerSecond.map { String(localized: "~\(String($0)) words/s") }
    }

    private func metric(_ text: String) -> some View {
        Text(text).font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            .frame(width: ModelLibraryColumns.size + Space.m, alignment: .trailing)
    }

    /// Split out: Xcode 26.6 could not type-check it inline.
    private var rowLabel: String {
        var parts: [String] = [model.name, ExternalModelText.subtitle(model, running: state == .running) ?? state.title,
                               ModelLibraryPolicy.size(model.bytes)]
        if let reason = model.unsupported { parts.append(reason) }
        if state == .available, let license = model.license { parts.append(license.label) }
        if let fit {
            parts.append(String(localized: "needs \(ModelLibraryPolicy.memory(fit))"))
            if let words = fit.wordsPerSecond { parts.append(String(localized: "about \(String(words)) words per second")) }
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: ModelLibraryColumns.spacing) {
            Button(action: select) {
                HStack(spacing: ModelLibraryColumns.spacing) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.name).font(.callout.weight(.medium)).foregroundStyle(.primary)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        statusLine.font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                        if let location = ExternalModelText.location(model) {
                            Text(location).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !compact {
                        metric(ModelLibraryPolicy.size(model.bytes))
                        metric(fit.map { String(localized: "needs \(ModelLibraryPolicy.memory($0))") } ?? "")
                        metric(speedText ?? "")
                    }
                }
                .padding(.vertical, Space.m).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(rowLabel)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help("Show details for \(model.name)")
            ModelLibraryRowAction(model: model, state: state, status: status, busy: busy, perform: perform, remove: remove)
                .frame(width: ModelLibraryColumns.status(compact: compact) + Control.height + Control.gap, alignment: .trailing)
        }
        .padding(.horizontal, Space.panel)
        .rowHover(hovering, selected: selected)
        .onHover { hovering = $0 }
    }
}

private struct ModelLibraryRowAction: View {
    let model: LocalModel
    let state: ModelLibraryPolicy.State
    let status: LocalModelStatus
    let busy: Bool
    let perform: (ModelsPageStore.Command) -> Void
    let remove: () -> Void

    // Start, Stop and Download fill the status column, so every row's button has one width and edge.
    var body: some View {
        HStack(spacing: Control.gap) {
            if model.installed, model.source == nil, state == .installed {
                Button("Delete", systemImage: "trash", action: remove).labelStyle(.iconOnly).buttonStyle(.iconAction)
                    .disabled(busy).help("Remove the Noodle copy of \(model.name)")
                    .accessibilityLabel("Delete \(model.name)")
            }
            switch state {
            case .running:
                Button("Stop", systemImage: "stop.fill") { perform(.stop) }
                    .buttonStyle(ControlButtonStyle(tint: Status.stopped, fill: true)).disabled(busy)
            case .installed:
                Button("Start", systemImage: "play.fill") { perform(.start(model.id)) }
                    .buttonStyle(ControlButtonStyle(tint: Status.running, fill: true))
                    .disabled(busy || status.phase != .stopped)
                    .help(status.phase == .stopped ? "Start \(model.name)" : "Stop the running model before starting another")
            case .available:
                ModelDownloadButton(model: model, symbol: "arrow.down") { perform(.download(model.id)) }
                    .buttonStyle(ControlButtonStyle(tint: .primary, fill: true)).disabled(busy)
            case .importNeeded where model.unsupported != nil:
                Text("Can't load").font(.caption).foregroundStyle(.secondary)
            default:
                HStack(spacing: 5) {
                    if state != .importNeeded { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                    Text(state.title).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ModelLibrarySelection: View {
    let model: LocalModel
    let status: LocalModelStatus
    let busy: Bool
    let remove: () -> Void
    let importModel: () -> Void
    let chat: () -> Void
    var record: ModelSpeeds.Record?
    @State private var moreOptions = false
    @State private var pinned: Bool?

    private var inUse: Bool { status.model == model.id && status.phase != .stopped }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.name).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if model.backend == .mlx, !inUse {
                Label {
                    Text("The first start sets up what this model needs. Allow a few GB of free disk space.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: "info.circle") }
                .font(.callout).foregroundStyle(.secondary)
            }
            if model.source != nil {
                ExternalModelNote(model: model)
            } else if !model.downloadable {
                Text(model.installed ? "Imported from your own model files."
                     : "Import the original model file or folder to use this model.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.installed || (!model.downloadable && model.source == nil) {
            HStack(spacing: 10) {
                if model.installed {
                    Button("Use in Chat", systemImage: "bubble.left.and.bubble.right", action: chat)
                        .buttonStyle(.primaryAction)
                        .disabled(busy)
                    Spacer()
                    if model.source == nil {
                        Button("Remove", systemImage: "trash", action: remove)
                            .buttonStyle(.neutralAction)
                            .disabled(busy || inUse)
                            .help(inUse ? "Stop the model before removing its files"
                                  : "Remove the Noodle copy of this model")
                    }
                } else if !model.downloadable {
                    Button("Import Model", systemImage: "square.and.arrow.down", action: importModel)
                        .buttonStyle(.neutralAction).disabled(busy)
                }
            }
            }
            if model.installed {
                Toggle("Never unload", isOn: Binding(
                    get: { pinned ?? ModelPinSetting.isPinned(model.id, root: NoodlePaths.resolve().root) },
                    set: { value in
                        pinned = value
                        Task { _ = await CLI.run(["model", value ? "pin" : "unpin", model.id], timeout: 60) }
                    }))
                    .help("A pinned model is never unloaded for being idle. Noodle unloads it only when memory is critical.")
            }
            if model.installed, model.kind == .chat {
                ModelBestSetupView(setup: .make(model, live: status, record: record))
            }
            if inUse, let note = status.memoryNote {
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
            // A plain toggle, not a disclosure arrow: engine detail stays out of the way until asked for.
            Button(moreOptions ? "Hide options" : "More options") { moreOptions.toggle() }
                .buttonStyle(.textLink).font(.callout)
            if moreOptions {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Runtime", value: model.backend.displayName)
                    LabeledContent("Format", value: model.backend == .mlx ? "MLX" : "GGUF")
                    LabeledContent("Model ID") {
                        Text(model.id).font(.callout.monospaced()).unhyphenated().textSelection(.enabled)
                    }
                    if let license = model.license {
                        LabeledContent("License") {
                            if let url = license.url { Link(license.name, destination: url).buttonStyle(.textLink) } else { Text(verbatim: license.name) }
                        }
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
                .transition(.opacity)
            }
        }
        .motion(Motion.snappy, value: moreOptions)
        .cardSurface()
    }
}
