import Foundation
import SwiftUI
import NoodleModels

struct ModelLibraryView: View {
    let store: ModelsPageStore
    let importModel: () -> Void
    let removeModel: (LocalModel) -> Void
    let selectModel: (LocalModel) -> Void
    @State private var query = ""
    @State private var filter: ModelLibraryFilter
    @State private var kind: ModelKindFilter?
    @State private var selectedID: String?
    @State private var benchmarks = ModelBenchmarks()
    let totalMemory: UInt64
    let bandwidth: Double

    init(store: ModelsPageStore, initialFilter: ModelLibraryFilter = .all, totalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
         bandwidth: Double = ModelLibraryPolicy.thisMacBandwidth(), importModel: @escaping () -> Void,
         removeModel: @escaping (LocalModel) -> Void, selectModel: @escaping (LocalModel) -> Void) {
        self.store = store
        self.importModel = importModel
        self.totalMemory = totalMemory
        self.bandwidth = bandwidth
        self.removeModel = removeModel
        self.selectModel = selectModel
        _filter = State(initialValue: initialFilter)
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 650
            let downloading = ModelLibraryPolicy.downloadingID(store.activity)
            let shown = ModelLibraryPolicy.models(store.models, query: query, filter: filter, downloading: downloading)
                .filter { kind?.matches($0.kind) ?? true }
            let selected = shown.first { $0.id == selectedID }
                ?? shown.first { $0.id == store.status.model } ?? shown.first
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.l) {
                        ModelLibraryControls(query: $query, filter: $filter, kind: $kind, compact: compact,
                                             busy: store.busy, models: store.models, downloading: downloading,
                                             importModel: importModel, refresh: { Task { await store.refresh(); await refreshAdvice() } })
                        if query.isEmpty, kind == nil, filter == .all || filter == .installed {
                            ModelForYouView(store: store, models: shown, memory: totalMemory, benchmarks: benchmarks,
                                            selectModel: selectModel)
                        }
                        if filter != .downloading, let hf = ModelLibraryHuggingFace.reference(query, catalog: store.models),
                           !store.models.contains(where: { $0.id == hf.id }) {
                            ModelLibraryHuggingFaceRow(reference: hf, busy: store.busy,
                                                       gated: ModelLibraryHuggingFace.isGated(store.problem, id: hf.id),
                                                       download: { Task { await store.perform(.download(hf.id)) } })
                        }
                        if filter == .downloading {
                            downloads(downloading)
                        } else if shown.isEmpty {
                            ModelLibraryEmpty(query: query, filter: filter, refreshing: store.activity == .refresh || (!store.hasLoaded && store.problem == nil),
                                              importModel: importModel, showAll: { query = ""; filter = .all; kind = nil })
                        } else {
                            list(shown, selected: selected, compact: compact)
                        }
                    }
                    .padding(Space.page)
                    .frame(maxWidth: 1160, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .motion(Motion.snappy, value: selected?.id)
                    .motion(Motion.snappy, value: downloading)
                }
                ModelMacFooter(installedCount: store.models.filter(\.installed).count)
            }
            .task {
                // Opening the library again picks up what other apps downloaded since; the page loads it the first time.
                if store.hasLoaded { await store.refreshWhenIdle() }
                await followBenchmarks()
            }
            .pageSummary(Fmt.count(store.models.count, "model"))
        }
    }

    /// The worker atomically renames each completed report. Watch only while the library is open.
    private func followBenchmarks() async {
        guard let home = store.chat.home else { return await refreshAdvice() }
        let folder = home.appending(path: "benchmarks/bugfix")
        let fd = open(folder.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return await refreshAdvice() }
        let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { continuation.yield(()) }
        source.setCancelHandler { close(fd) }
        source.resume()
        defer { source.cancel() }
        await refreshAdvice()
        for await _ in changes { await refreshAdvice() }
    }

    private func refreshAdvice() async {
        await store.loadContainerMemory()
        if let home = store.chat.home {
            let updated = await ModelBenchmarks.load(home: home)
            if !Task.isCancelled { benchmarks = updated }
        }
    }

    @ViewBuilder private func downloads(_ id: String?) -> some View {
        if let id {
            ModelActiveDownload(model: store.models.first { $0.id == id }, id: id, progress: store.downloadProgress,
                                cancelling: store.cancellingDownload, cancel: { store.cancelDownload() })
                .transition(.opacity)
        } else {
            ModelDownloadsEmpty { filter = .all }
        }
    }

    @ViewBuilder private func list(_ shown: [LocalModel], selected: LocalModel?, compact: Bool) -> some View {
        let others = shown.filter { $0.source != nil }
        let groups = ModelLibraryPolicy.sections(shown.filter { $0.source == nil }, totalMemory: totalMemory, bandwidth: bandwidth,
                                                 picks: false)
        VStack(alignment: .leading, spacing: Space.l) {
            ForEach(groups.tiers, id: \.tier) { group in
                section(Text(group.tier.title), group.models, selected: selected, compact: compact)
                details(selected, in: group.models)
            }
            if !others.isEmpty {
                section(Text("On this Mac from other apps"), others, selected: selected, compact: compact)
                details(selected, in: others)
            }
        }
        .motion(Motion.snappy, value: shown.map(\.id))
    }

    /// The selected model's card, right under the group its row is in.
    @ViewBuilder private func details(_ selected: LocalModel?, in group: [LocalModel]) -> some View {
        // A downloadable model not yet on this Mac already has its Download button in the row; the card would hold only "More options".
        if let selected, group.contains(where: { $0.id == selected.id }), selected.installed || !selected.downloadable {
            ModelLibrarySelection(model: selected, status: store.status, busy: store.busy,
                                  importModel: importModel, chat: { selectModel(selected) },
                                  record: store.speeds[selected.id])
            .id(selected.id)
            .transition(.opacity)
        }
    }

    private func fit(_ model: LocalModel) -> ModelFit? {
        ModelLibraryPolicy.libraryFit(model, totalMemory: totalMemory, bandwidth: bandwidth)
    }

    private func section(_ title: Text, _ models: [LocalModel], selected: LocalModel?, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("\(title) · \(models.count)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader).padding(.horizontal, Space.panel)
            VStack(spacing: 0) {
                ForEach(models) { model in
                    let fit = fit(model)
                    ModelLibraryRow(model: model, status: store.status, activity: store.activity,
                                    progress: store.downloadProgress, busy: store.busy,
                                    selected: selected?.id == model.id, compact: compact,
                                    fit: fit, measured: store.speeds[model.id]?.tokensPerSecond,
                                    fitReason: ModelLibraryPolicy.fitReason(fit, totalMemory: totalMemory),
                                    budgetLabel: ModelLibraryPolicy.budgetLabel(model, totalMemory: totalMemory,
                                                                                containerBytes: store.containerBytes),
                                    remove: { removeModel(model) },
                                    select: { selectedID = model.id },
                                    perform: { command in Task { await store.perform(command) } })
                        .transition(.row)
                }
            }
            .clipShape(.rect(cornerRadius: Radius.card, style: .continuous))
            .cardSurface(padding: 0, tinted: false)
        }
    }
}
