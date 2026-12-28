import SwiftUI
import Testing
@testable import NoodleApp

/// The Models pages in each demo state, read from the view tree.
@MainActor @Suite struct ModelsContentTests {
    private func page(_ state: ModelsPageStore.DemoState, _ name: String, shows: [String], tab: Route = .chat,
                      filter: ModelLibraryFilter = .all, sourceLocation: SourceLocation = #_sourceLocation) {
        let view = ModelsPage(store: ModelsPageStore(demo: true, demoState: state), section: tab, libraryFilter: filter, inlineHeader: true)
        PageContentTests.page(view, "models-\(name)", route: tab, shows: shows, sourceLocation: sourceLocation)
    }

    @Test func storesAreSharedPerMode() {
        #expect(ModelsPage(demo: false).store === ModelsPage(demo: false).store)
        #expect(ModelsPage(demo: true).store !== ModelsPage(demo: false).store)
    }

    @Test func chat() {
        page(.installed, "installed", shows: ["Gemma 4 E2B", "Stopped", "Ready to chat once it starts."])
        // New Chat lives in the window toolbar, outside this inline page.
        page(.starting, "starting", shows: ["Starting"])
        page(.running, "running", shows: ["Ready", "Stop Gemma 4 E2B"])
        page(.receiving, "receiving", shows: ["Responding", "Cancel response"])
        page(.mlxRunning, "mlx-running", shows: ["Qwen 3 0.6B", "MLX"])
        // The reply is drawn by an AppKit text view the SwiftUI tree does not expose: check what it is given.
        #expect(ModelsPageStore(demo: true, demoState: .running).response.text.contains("running locally"))
        page(.mlxReceiving, "mlx-receiving", shows: ["Qwen 3 0.6B", "Responding", "Cancel response"])
        page(.firstRun, "first-run", shows: ["Your models. On your Mac.", "Qwen 3.5 4B", "Runs well", "Download"])
        page(.downloading, "downloading", shows: ["Downloading Gemma 4 E2B · 43%", "Cancel"])
        page(.memoryShort, "memory-short", shows: ["short on memory", "Close a few apps", "Try Again"])
        page(.failed, "error", shows: ["Download failed", "connection dropped", "Try Again", "Dismiss"])
    }

    @Test func library() {
        page(.installed, "library", shows: ["This Mac has", "Gemma 4 E2B", "Installed", "On this Mac", "Available"], tab: .library)
        page(.downloading, "download", shows: ["Downloading model", "43%", "3.35 GB"], tab: .library, filter: .downloading)
        page(.verifying, "verify", shows: ["Verifying download", "checksum"], tab: .library, filter: .downloading)
        page(.mlxRunning, "mlx-library", shows: ["Qwen 3 0.6B", "Running"], tab: .library)
        page(.firstRun, "library-fit", shows: ["Qwen 3.5 4B", "Llama 70B", "Too big for this Mac"], tab: .library)
    }

    @Test func connectionsAndCreate() {
        page(.running, "connections", shows: ["This Mac", "Compose and k3s", "Show key", "Make a request", "Other devices", "Chat on Your Phone…"], tab: .connections)
        page(.installed, "create", shows: ["Image", "Speech", "Create", "Steps", "FLUX.2 klein", "What you make"], tab: .create)
    }

    /// At the minimum window width the compact header keeps the status, picker and Stop, and leaves the backend to the picker.
    @Test func compactHeaderKeepsEveryControl() {
        let store = ModelsPageStore(demo: true, demoState: .mlxRunning)
        let model = store.models.first { $0.id == store.status.model }
        ViewText(ModelWorkspaceHeader(store: store, selected: model, select: { _ in }, compact: true), "models-header-compact")
            .expect(shows: ["Ready", "Qwen 3 0.6B", "Stop"], hides: ["MLX · Metal"])
    }

    /// Start and Stop moved from the Models toolbar to the sidebar card: the control shows the one that applies.
    @Test func serverControlShowsStopWhenRunningAndStartWhenNot() {
        let running = ModelsPageStore(demo: true, demoState: .running)
        let stopped = ModelsPageStore(demo: true, demoState: .installed)
        ViewText(ModelServerControl(store: running, selected: running.selectedModel), "model-server-control-running")
            .expect(shows: ["Stop"], hides: ["Start"])
        ViewText(ModelServerControl(store: stopped, selected: stopped.selectedModel), "model-server-control-stopped")
            .expect(shows: ["Start"], hides: ["Stop"])
    }
}
