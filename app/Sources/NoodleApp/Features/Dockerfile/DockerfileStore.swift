import Foundation
import Observation
import NoodleCore

/// One open Dockerfile: its text, the suggestions, fixes after review, and a build of its folder.
@MainActor @Observable
final class DockerfileStore {
    let file: URL
    private(set) var loaded: DockerfileFolder?
    private(set) var findings: [DockerfileFinding] = []
    var selectedLine: Int?
    var reviewing: DockerfileFinding?
    var error: String?
    /// Plain-language notes the app writes itself, so they translate.
    var notice: LocalizedStringResource?
    let build = DockerfileBuild()

    init(file: URL) { self.file = file }

    private(set) var lines: [String] = []

    func load() async {
        let file = file
        do {
            let folder = try await blocking { try DockerfileFolder.read(file) }
            loaded = folder
            lines = DockerfileDocument(folder.text).lines
            findings = folder.findings
        } catch { self.error = error.localizedDescription }
    }

    /// The lines a fix removes and adds, for the review sheet.
    func diff(_ fix: DockerfileFix) -> (removed: [String], added: [String]) {
        guard let loaded else { return ([], []) }
        return (fix.removed(from: loaded.text(for: fix.file)), fix.replacement)
    }

    /// Writes the reviewed fix, but only if the file still holds what the person reviewed.
    func apply(_ finding: DockerfileFinding) async {
        guard let fix = finding.fix, let reviewed = loaded else { return }
        do {
            let current = try await blocking { try DockerfileFolder.read(reviewed.file) }
            guard current.text(for: fix.file) == reviewed.text(for: fix.file) else {
                notice = "The file changed since Noodle read it. Review the suggestion again."
                await load()
                return
            }
            guard let updated = fix.apply(to: current.text(for: fix.file)) else { await load(); return }
            let target = current.url(for: fix.file)
            // In place on the real file: symlinks stay links, permissions stay, and read-only files are refused.
            try await blocking { try DockerfileFolder.write(updated, to: target, within: current.folder) }
        } catch { self.error = error.localizedDescription }
        await load()
    }

    func startBuild(paths: NoodlePaths) {
        guard let loaded else { return }
        build.start(file: loaded.file, folder: loaded.folder, paths: paths)
    }
}
