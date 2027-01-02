import AppKit
import SwiftUI

enum ImageTab: String, CaseIterable, Identifiable {
    case info = "Info", layers = "Layers", security = "Security"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .info: String(localized: "Info")
        case .layers: String(localized: "Layers")
        case .security: String(localized: "Security")
        }
    }
}

struct ImageInspector: View {
    let env: AppEnvironment
    let image: ImageSummary
    /// The selected row: a tag, or the ID of an untagged image.
    let reference: String
    var initialTab: ImageTab = .info
    let close: () -> Void
    @State private var tab: ImageTab?
    @State private var layers: [ImageLayerRow]?
    @State private var layerFailure: String?
    @State private var showRun = false
    @State private var versionID: String?

    /// The version the tabs describe; nil when the tag holds only one.
    private var version: ImagePlatform? {
        guard image.platforms.count > 1 else { return nil }
        return image.platforms.first { $0.id == versionID } ?? image.platforms.first { $0.id == image.id } ?? image.platforms.first
    }
    private var shownImage: ImageSummary {
        guard let version else { return image }
        var one = image
        one.id = version.id; one.size = version.size
        return one
    }
    private var shown: ImageTab { tab ?? initialTab }
    private var users: [ContainerSummary] { env.containers.items.filter(image.isUsed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ImageGlyph(reference: reference)
                    DetailTitle(image.repoTags.contains(reference) ? reference : image.displayName)
                    Spacer()
                    Button("Close Details", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(.borderless).hoverFill()
                        .tint(.primary).help("Close details")
                }
                ChipTabBar(tabs: ImageTab.allCases, selection: Binding(get: { shown }, set: { tab = $0 }),
                           title: \.title, compact: true)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("View")
                if let version { versionPicker(version) }
            }.padding(Space.panel)
            Divider()
            ZStack(alignment: .topLeading) {
                switch shown {
                case .info: ScrollView { info.padding(Space.panel).frame(maxWidth: .infinity, alignment: .leading) }
                case .layers:
                    ImageLayersTab(rows: layers ?? [], loading: layers == nil, failure: layerFailure)
                        .task(id: shownImage.id) { await loadLayers(shownImage.id) }
                case .security: ImageSecurityTab(env: env, image: shownImage).id(shownImage.id)
                }
            }
            .transition(.swap)
            .id(shown)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .motion(Motion.snappy, value: shown)
        .onChange(of: shownImage.id) { layers = nil; layerFailure = nil }
    }

    private func versionPicker(_ version: ImagePlatform) -> some View {
        HStack(spacing: Space.s) {
            Text("Version").foregroundStyle(.secondary)
            MenuPicker(title: String(localized: "Version"), value: version.label,
                       selection: Binding(get: { version.id }, set: { versionID = $0 })) {
                ForEach(image.platforms) { Text($0.label).tag($0.id) }
            }
            Text("\(image.platforms.count) versions under this tag").font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func loadLayers(_ id: String) async {
        guard layers == nil || layerFailure != nil else { return }
        async let catalog = CatalogImageLayer.load(id, demo: env.demo)
        var history: [ImageHistory] = []
        var failure: String?
        do {
            history = try await env.service.imageHistory(id)
        } catch { failure = error.localizedDescription }
        let rows = await ImageLayerRow.merge(history: history, catalog: catalog)
        guard !Task.isCancelled else { return }
        layers = rows
        layerFailure = rows.isEmpty ? failure : nil
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 16) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow { Text("Size").foregroundStyle(.secondary); Text(Fmt.bytes(shownImage.size)).monospacedDigit() }
                // Docker gives one date, the one of the version a plain `docker run` picks.
                if shownImage.id == image.id {
                    GridRow { Text("Created").foregroundStyle(.secondary); Text(Fmt.ago(image.created)) }
                }
                GridRow {
                    Text("ID").foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Text(shownImage.shortID).font(.callout.monospaced()).unhyphenated().textSelection(.enabled)
                        Button("Copy ID", systemImage: "doc.on.doc") {
                            copyToPasteboard(shownImage.id)
                        }.labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).hoverFill().help("Copy the full image ID")
                    }
                }
            }
            section("Tags") {
                if image.repoTags.isEmpty { Text("Untagged").foregroundStyle(.secondary) }
                ForEach(image.repoTags, id: \.self) { Text($0).font(.callout.monospaced()).unhyphenated().textSelection(.enabled) }
            }
            section("Containers") {
                if users.isEmpty { Text("No container uses this image.").foregroundStyle(.secondary) }
                ForEach(users) { container in
                    HStack(spacing: Space.s) {
                        StateDot(state: container.state)
                        Button(container.name) { env.nav.open(container: container.id) }.buttonStyle(.textLink)
                            .help(container.status).accessibilityValue(container.status)
                        if version != nil, let used = image.platforms.first(where: { $0.id == container.imageID }) {
                            Text(used.label).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if showRun {
                ImageRunForm(env: env, reference: reference, platform: version) { showRun = false }
            } else {
                Button("Run Image", systemImage: "play.fill") { showRun = true }.disabled(env.demo)
            }
        }
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
    }
}
