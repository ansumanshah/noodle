import NoodleCore
import Observation
import SwiftUI

/// The Compose projects that use the models from their containers. The engine decides; this shows it and changes it.
@MainActor @Observable
final class ModelProjectsStore {
    /// Nil until the engine answered.
    private(set) var projects: [ModelProjectAccess]?
    private(set) var changing: ModelProjectAccess.ID?
    var problem: String?
    /// The engine runs but cannot say who may use the models.
    private(set) var unavailable: String?
    @ObservationIgnored private let service: any DockerService

    init(service: any DockerService) { self.service = service }

    func load() async {
        guard changing == nil else { return }
        do {
            let found = try await service.modelProjects()
            guard changing == nil else { return }
            // The first list opens at its full size; growing the card would cut its rows on the way.
            var first = Transaction()
            first.disablesAnimations = projects == nil
            withTransaction(first) { (projects, unavailable) = (found, nil) }
        } catch let error as HTTPFailure {
            unavailable = error.localizedDescription
        } catch {
            // No engine to ask. It may be starting; the list it gave before stays.
        }
    }

    func set(_ project: ModelProjectAccess, allowed: Bool) async {
        guard changing == nil else { return }
        changing = project.id
        problem = nil
        do { try await service.setModelProject(project, allowed: allowed) } catch { problem = "\(project.name): \(error.localizedDescription)" }
        changing = nil
        await load()
    }
}

/// Connections > Compose projects: who may use the models without a key, with the choice to give or take it back.
struct ModelProjectsCard: View {
    let visible: Bool
    @State private var store: ModelProjectsStore

    init(demo: Bool, visible: Bool = true, store: ModelProjectsStore? = nil) {
        self.visible = visible
        _store = State(initialValue: store ?? ModelProjectsStore(service: demo ? DemoDocker(mode: .normal) : DockerAPI(path: NoodlePaths.resolve().socket.path)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.panel) {
            Label("Compose projects", systemImage: "square.stack.3d.up").font(.headline)
            Text("A project with a models section in its Compose file can use the models on this Mac. Any other project can call model-runner.docker.internal once you allow it here.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let projects = store.projects {
                if projects.isEmpty {
                    Text("No project has asked for a model yet.").font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(projects) { project in
                            if project != projects.first { Divider() }
                            row(project)
                        }
                    }
                }
            } else if store.unavailable == nil {
                Text("The projects appear here once Noodle’s engine is running.").font(.callout).foregroundStyle(.secondary).transition(.swap)
            }
            if let problem = store.problem ?? store.unavailable {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Status.errorInk)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardSurface()
        .motion(Motion.standard, value: store.projects)
        .task(id: visible) {
            // A project that is turned away while the page is open shows up by itself.
            while visible, !Task.isCancelled {
                await store.load()
                try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
            }
        }
    }

    private func row(_ project: ModelProjectAccess) -> some View {
        HStack(spacing: Space.m) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(project.name).font(.callout.weight(.medium)).lineLimit(1)
                Text(Self.explanation(project.state)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !project.folder.isEmpty {
                    Text((project.folder as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle).help(project.folder)
                }
            }
            Spacer(minLength: Space.m)
            Button(project.mayUseModels ? "Remove Access" : "Allow") {
                Task { await store.set(project, allowed: !project.mayUseModels) }
            }
            .buttonStyle(.neutralAction).disabled(store.changing != nil)
            .accessibilityLabel(project.mayUseModels ? "Remove access for \(project.name)" : "Allow \(project.name)")
            .help(project.mayUseModels ? "Its next request is refused. An answer being written is finished."
                  : "Every container of this project can use the models")
        }
        .padding(.vertical, Space.s)
    }

    static func explanation(_ state: ModelProjectAccess.State) -> LocalizedStringKey {
        switch state {
        case .asked: "Can use the models. Its Compose file asks for one."
        case .allowed: "Can use the models. You allowed it."
        case .refused: "Cannot use the models. You removed its access."
        case .waiting: "Tried to use the models and was turned away."
        }
    }
}
