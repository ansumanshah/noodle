import SwiftUI

/// This chat's search folders, shown beside the other attachment chips: progress while indexing, then what was
/// searched and skipped. Each chip can stop, resume, retry or download the search model.
struct ModelFolderChips: View {
    let store: ModelsPageStore

    var body: some View {
        HStack(spacing: Space.s) {
            ForEach(store.searchFolders) { folder in
                ModelFolderChip(name: folder.name, phase: store.folders.phases[folder.id],
                                downloadSize: store.defaultEmbeddingModel.map { ByteCountFormatter.string(fromByteCount: Int64($0.bytes), countStyle: .file) },
                                downloading: store.busy,
                                act: { action(folder.id, $0) })
                    .transition(.row)
            }
        }
        .motion(value: store.searchFolders.map(\.id))
        .task(id: "\(store.chat.current?.id.uuidString ?? "")-\(store.status.phase == .ready)-\(store.embeddingModel?.id ?? "")") {
            store.refreshSearchFolders()
        }
    }

    private func action(_ id: UUID, _ action: ModelFolderChip.Action) {
        switch action {
        case .stop: store.folders.cancel(id)
        case .retry: store.indexSearchFolder(id)
        case .download: Task { await store.downloadEmbeddingModel() }
        case .remove: store.removeSearchFolder(id)
        }
    }
}

struct ModelFolderChip: View {
    enum Action { case stop, retry, download, remove }

    let name: String
    let phase: ModelFolderStore.Phase?
    var downloadSize: String?
    var downloading = false
    let act: (Action) -> Void

    private var progress: Double? {
        guard case .indexing(let value)? = phase, value.total > 0 else { return nil }
        return Double(value.done) / Double(value.total)
    }

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: icon).foregroundStyle(iconStyle).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(ModelFolderStatus.line(phase)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .contentTransition(.numericText())
                    .motion(value: ModelFolderStatus.line(phase))
            }
            .frame(maxWidth: ModelsChrome.chipTextWidth, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            trailing
        }
        .padding(.horizontal, Space.s).frame(height: Control.height)
        .background(alignment: .bottomLeading) {
            if let progress {
                GeometryReader { proxy in
                    Capsule().fill(WorkspaceStyle.models.base).frame(width: proxy.size.width * progress, height: ModelsChrome.chipProgress)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .motion(Motion.standard, value: progress)
            }
        }
        .controlSurface()
        .clipShape(.rect(cornerRadius: Control.radius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search folder \(name), \(ModelFolderStatus.line(phase))")
        .help(ModelFolderStatus.details(phase))
    }

    private var icon: String {
        if case .failed? = phase { return "exclamationmark.triangle.fill" }
        return "text.magnifyingglass"
    }

    private var iconStyle: Color {
        if case .failed? = phase { return Status.warningInk }
        return .secondary
    }

    @ViewBuilder private var trailing: some View {
        switch phase {
        case .indexing?: button("Stop indexing \(name)", "stop.circle.fill", .stop)
        case .needsModel?:
            Group {
                if let downloadSize { Button("Download \(downloadSize)") { act(.download) } } else { Button("Download") { act(.download) } }
            }
            .controlSize(.small).disabled(downloading)
            .help("Download a small embedding model that runs on this Mac, then index the folder")
        case .stopped?, .failed?: button("Index \(name) again", "arrow.clockwise.circle.fill", .retry)
        default: EmptyView()
        }
        button("Remove \(name)", "xmark.circle.fill", .remove)
    }

    private func button(_ label: LocalizedStringKey, _ symbol: String, _ action: Action) -> some View {
        Button(label, systemImage: symbol) { act(action) }
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
    }
}
