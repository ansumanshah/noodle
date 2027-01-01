import SwiftUI
import NoodleCore

/// A Dockerfile opened from Finder: the file, suggestions tied to its lines, and a Build button for its folder.
struct DockerfileView: View {
    static let sourceMinWidth: CGFloat = 340
    static let suggestionsMinWidth: CGFloat = 260
    static let suggestionsIdealWidth: CGFloat = 320
    @Bindable var store: DockerfileStore

    var body: some View {
        VStack(spacing: 0) {
            header
            if let error = store.error { ErrorBanner(message: error) { store.error = nil } }
            if let notice = store.notice { ErrorBanner(message: String(localized: notice)) { store.notice = nil } }
            Divider()
            if store.loaded == nil && store.error == nil {
                ProgressView("Reading the Dockerfile").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    DockerfileSourceView(store: store).frame(minWidth: Self.sourceMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                    DockerfileSuggestions(store: store)
                        .frame(minWidth: Self.suggestionsMinWidth, idealWidth: Self.suggestionsIdealWidth, maxHeight: .infinity)
                }
            }
            if store.build.phase != .idle { DockerfileBuildLog(build: store.build) }
        }
        .task { await store.load() }
        .sheet(item: $store.reviewing) { DockerfileFixReview(store: store, finding: $0) }
        .motion(Motion.standard, value: store.build.phase)
        .motion(Motion.standard, value: store.error)
    }

    private var header: some View {
        HStack(spacing: Control.gap) {
            Image(systemName: "doc.text").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(store.file.lastPathComponent).font(.headline).lineLimit(1)
                Text(store.file.deletingLastPathComponent().path).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: Space.s)
            Button("Show in Builds") { AppEnvironment.shared.showMainWindow(.route(.builds)) }
            if store.build.phase == .running {
                Button("Stop Build") { store.build.stop() }
            }
            Button("Build", systemImage: "hammer") { store.startBuild(paths: AppEnvironment.shared.paths) }
                .buttonStyle(.primaryAction)
                .disabled(store.loaded == nil || store.build.phase == .running)
                .help(Text("Builds this folder with Noodle and tags the image \(DockerfileBuild.tag(for: store.file.deletingLastPathComponent()))."))
        }
        .padding(.horizontal, Space.panel).padding(.vertical, Space.m)
    }
}

/// Build output under the file, newest line in view.
struct DockerfileBuildLog: View {
    static let height: CGFloat = 180
    let build: DockerfileBuild

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                switch build.phase {
                case .running: ProgressView().controlSize(.small); Text("Building \(build.tag)…")
                case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(Status.runningInk); Text("Built \(build.tag)")
                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Status.errorInk); Text("The build failed. Its full log is in Builds.")
                case .idle: EmptyView()
                }
            }
            .font(.callout)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(build.log.enumerated()), id: \.offset) { Text($0.element).id($0.offset) }
                    }
                    .font(.caption.monospaced()).unhyphenated().textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: build.log.count) { _, count in proxy.scrollTo(count - 1, anchor: .bottom) }
            }
            .box(padding: Space.s)
        }
        .padding(Space.panel)
        .frame(height: Self.height)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
