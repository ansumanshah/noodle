import AppKit
import NoodleCore
import SwiftUI
import NoodleModels

struct ModelConnections: View {
    let store: ModelsPageStore
    var windowVisible = true
    @State private var example = ModelRequestExample.curl
    @State private var shownKey: String?
    @State private var copiedKey = false
    @State private var copiedExample = false
    /// Containers cannot reach the server at this Mac's own address; the engine gives them one that only runs models.
    @State private var containerURL: URL?

    private var baseURL: URL? { store.status.namedBaseURL ?? store.status.baseURL }
    private var ready: Bool { store.status.phase == .ready }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.page) {
                if ready, let baseURL {
                    serverDetails(baseURL: baseURL)
                    ModelConnectApps(store: store, baseURL: baseURL)
                    requestExample(baseURL: baseURL)
                    if let metrics = store.generationMetrics {
                        ModelConnectionMetrics(metrics: metrics)
                    }
                } else {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: "network").font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: Tile.size, height: Tile.size)
                            .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: Radius.panel, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(store.status.phase == .starting ? "Starting your model" : "Use Noodle from other apps")
                                .font(.headline)
                            Text("Start a model and other apps on this Mac can use it. The address to paste in appears here.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if store.status.phase != .starting {
                                ModelServerControl(store: store, selected: store.selectedModel).padding(.top, Space.xs)
                            }
                        }
                    }
                    .cardSurface()
                }
                ModelProjectsCard(demo: store.demo, visible: windowVisible)
                ModelNetworkCard(store: store)
            }
            .frame(maxWidth: 850, alignment: .leading)
            .padding(Space.page)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .pageSummary(String(localized: "Use Noodle from other apps"))
        .motion(Motion.standard, value: containerURL)
        .task(id: [ready, windowVisible]) {
            guard ready, windowVisible else { return }
            let service: any DockerService = store.demo ? DemoDocker(mode: .normal) : DockerAPI(path: NoodlePaths.resolve().socket.path)
            // The engine may still be starting. Ends with the first answer.
            repeat {
                if let url = (try? await service.modelConnection()).flatMap({ URL(string: $0.host + "/v1") }) { containerURL = url; return }
                try? await Task.sleep(for: .seconds(3), tolerance: .seconds(1))
            } while !Task.isCancelled
        }
        .onChange(of: store.status.model) { shownKey = nil; copiedKey = false; copiedExample = false }
        .onChange(of: store.status.phase) { shownKey = nil; copiedKey = false; copiedExample = false }
    }

    private func serverDetails(baseURL: URL) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Ready to use", systemImage: "network").font(.headline)
                Spacer()
                HStack(spacing: 5) {
                    ModelStatusDot(color: Status.running)
                    Text("Ready").font(.caption.weight(.medium))
                }
                .foregroundStyle(Status.runningInk)
                .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                .background(Status.running.opacity(0.12), in: Capsule())
            }
            ModelEndpointAddress(title: String(localized: "This Mac"), url: baseURL)
            if let workload = store.status.workloadBaseURL {
                ModelEndpointAddress(title: String(localized: "Compose and k3s"), url: workload)
            }
            if let containerURL {
                ModelEndpointAddress(title: String(localized: "Inside containers"), url: containerURL)
                Text("Copy it for an app in a container. Its key is part of the address, so any API key works there.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 12) {
                GridRow {
                    label("API key")
                    HStack(spacing: 12) {
                        Text(shownKey ?? "••••••••••••••••••••").font(.callout.monospaced()).unhyphenated().textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle).accessibilityLabel(shownKey == nil ? "API key hidden" : "API key")
                        Spacer(minLength: 8)
                        if let shownKey {
                            Button(copiedKey ? "Copied" : "Copy key", systemImage: copiedKey ? "checkmark" : "doc.on.doc") {
                                copyToPasteboard(shownKey, concealed: true)
                                copiedKey = true
                            }
                            .buttonStyle(.neutralAction)
                        } else {
                            Button("Show key") { Task { shownKey = await store.connectionKey() } }
                                .buttonStyle(.neutralAction)
                                .disabled(store.busy)
                        }
                    }
                }
                if let id = store.status.model {
                    GridRow {
                        label("Model ID")
                        Text(id).font(.callout.monospaced()).unhyphenated().textSelection(.enabled)
                            .lineLimit(2).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let backend = store.status.backend {
                    GridRow {
                        label("Runtime")
                        Text(backend.displayName).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            Text("Paste the address and key into the other app’s settings.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .cardSurface()
    }

    private func label(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(.secondary)
    }

    private func requestExample(baseURL: URL) -> some View {
        let kind = store.models.first { $0.id == store.status.model }?.kind ?? .chat
        let code = example.code(baseURL: baseURL, model: MLXServeLaunch.modelID(store.status.model ?? "local"), kind: kind)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Make a request").font(.headline)
                Spacer(minLength: 16)
                Picker("Request language", selection: $example) {
                    ForEach(ModelRequestExample.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 160)
            }
            Text("Set NOODLE_API_KEY to your API key.")
                .font(.caption).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                HStack {
                    Text(example.rawValue).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Button(copiedExample ? "Request Copied" : "Copy Request", systemImage: copiedExample ? "checkmark" : "doc.on.doc") {
                        copyToPasteboard(code)
                        copiedExample = true
                    }
                    .buttonStyle(.borderless).hoverFill().font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .contentTransition(.symbolEffect(.replace))
                }
                .padding(.horizontal, Space.panel).padding(.vertical, Space.s)
                .background(Color.secondary.opacity(0.08))
                Divider()
                ScrollView(.horizontal) {
                    Text(code)
                        .font(.system(size: 12, design: .monospaced)).unhyphenated().textSelection(.enabled)
                        .padding(Space.panel).frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Color.secondary.opacity(0.07))
            }
            .clipShape(.rect(cornerRadius: Radius.panel, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(.primary.opacity(0.08)) }
        }
        .cardSurface()
        .onChange(of: example) { copiedExample = false }
    }
}
