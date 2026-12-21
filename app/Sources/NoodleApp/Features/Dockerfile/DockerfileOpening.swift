import Foundation
import NoodleCore

/// Where an opened Dockerfile goes: a window in this process, or the full app when only the menu bar copy runs.
@MainActor protocol DockerfilePresenting {
    func present(_ file: URL)
    /// Starts the full app with these launch arguments and leaves the menu bar copy.
    func relaunchFullApp(arguments: [String])
}

/// Files from Finder (Open With, the Dock, `noodle open`) and from the menu bar copy's handover.
@MainActor enum DockerfileOpening {
    /// `--flag=value` form: a bare path argument would be opened by AppKit as a document a second time.
    nonisolated static let argumentPrefix = "--open-dockerfile="

    static func handle(_ urls: [URL], menuBarOnly: Bool, presenter: some DockerfilePresenting,
                       fileManager: FileManager = .default) {
        // A folder opens the Dockerfile inside it; anything else the person chose to open is shown as it is.
        let files = urls.compactMap { DockerfileFolder.resolve($0, fileManager: fileManager) }
        guard !files.isEmpty else { return }
        if menuBarOnly {
            presenter.relaunchFullApp(arguments: files.map { argumentPrefix + $0.path })
        } else {
            files.forEach(presenter.present)
        }
    }

    /// Files the menu bar copy handed over at launch.
    nonisolated static func files(fromArguments arguments: [String]) -> [URL] {
        arguments.filter { $0.hasPrefix(argumentPrefix) }.map { URL(fileURLWithPath: String($0.dropFirst(argumentPrefix.count))) }
    }
}
