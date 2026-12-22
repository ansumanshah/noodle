import AppKit
import Observation
import UniformTypeIdentifiers

/// The system's default app per file type, behind a protocol so the Settings logic is tested with a fake.
@MainActor protocol DefaultAppSetting {
    var thisApp: URL { get }
    func defaultApp(for type: UTType) -> URL?
    func setDefaultApp(_ app: URL, for type: UTType) async throws
}

struct WorkspaceDefaultApp: DefaultAppSetting {
    var thisApp: URL { Bundle.main.bundleURL }
    func defaultApp(for type: UTType) -> URL? { NSWorkspace.shared.urlForApplication(toOpen: type) }
    func setDefaultApp(_ app: URL, for type: UTType) async throws {
        try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
    }
}

/// "Open Dockerfiles with Noodle": changes the default only when the person presses it, and remembers the app it
/// replaced so Restore puts it back. macOS picks apps by extension, so this covers `.dockerfile` and `.containerfile`;
/// files named plain `Dockerfile` have none and cannot get a default app.
@MainActor @Observable
final class DockerfileDefaultApp {
    static let previousKey = "dockerfileDefaultPrevious"
    static let extensions = ["dockerfile", "containerfile"]

    private let setting: any DefaultAppSetting
    private let defaults: UserDefaults
    private let lookUpTypes: () -> [UTType]
    private(set) var current: URL?
    private(set) var busy = false
    var error: String?

    init(
        setting: any DefaultAppSetting = WorkspaceDefaultApp(), defaults: UserDefaults = .standard,
        lookUpTypes: @escaping () -> [UTType] = { DockerfileDefaultApp.extensions.compactMap { UTType(filenameExtension: $0, conformingTo: .data) } }
    ) {
        self.setting = setting
        self.defaults = defaults
        self.lookUpTypes = lookUpTypes
    }

    /// Each type once: macOS maps both extensions to one type once Noodle is registered, and to two before that.
    var types: [UTType] {
        var seen: Set<UTType> = []
        return lookUpTypes().filter { seen.insert($0).inserted }
    }
    var isNoodle: Bool { current.map { Self.same($0, setting.thisApp) } ?? false }
    /// The app Noodle replaced, per type identifier.
    var previous: [String: URL] {
        (defaults.dictionary(forKey: Self.previousKey) as? [String: String] ?? [:]).mapValues { URL(fileURLWithPath: $0) }
    }
    /// Only a real app bundle can be registered; a development run from a build folder cannot.
    var canChange: Bool { setting.thisApp.pathExtension == "app" }

    func refresh() { current = types.first.flatMap { setting.defaultApp(for: $0) } }

    func makeNoodleDefault() async {
        guard !busy, canChange, !isNoodle else { return }
        busy = true
        defer { busy = false; refresh() }
        var saved: [String: String] = [:]
        for type in types {
            if let app = setting.defaultApp(for: type), !Self.same(app, setting.thisApp) { saved[type.identifier] = app.path }
        }
        defaults.set(saved, forKey: Self.previousKey)
        for type in types {
            guard await set(setting.thisApp, for: type) else { return }
        }
    }

    /// Puts back each type's earlier app. A type that had none keeps Noodle; Finder's Get Info can change it.
    func restorePrevious() async {
        let previous = self.previous
        guard !busy, !previous.isEmpty else { return }
        busy = true
        defer { busy = false; refresh() }
        var remaining = previous
        for type in types {
            guard let app = previous[type.identifier] else { continue }
            if await set(app, for: type) { remaining[type.identifier] = nil }
        }
        defaults.set(remaining.mapValues(\.path), forKey: Self.previousKey)
    }

    private func set(_ app: URL, for type: UTType) async -> Bool {
        do {
            try await setting.setDefaultApp(app, for: type)
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private static func same(_ a: URL, _ b: URL) -> Bool { a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }
}
