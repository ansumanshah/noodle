import AppKit
import NoodleCore
import UniformTypeIdentifiers

/// Clicking a citation opens its file in its default app; Option-click, and any file that could run, reveal it in Finder.
/// shortcut: opens the file, not the cited page or line; jumping there needs a per-app handoff (Preview has no URL for a page).
enum ModelFolderCitation {
    enum Action: Equatable {
        case open(URL)
        case reveal(URL)
    }

    /// Link schemes a click in the transcript may follow. Anything else (file, x-apple, custom app schemes) is ignored.
    static let clickableSchemes: Set<String> = ["https", "mailto", ModelFolderPrompt.scheme]

    /// nil refuses: the file is not in the folder's index, is gone, or resolves (through a link) outside the folder.
    static func action(for target: ModelFolderPrompt.Target, root: URL, indexed: Set<String>, reveal: Bool) -> Action? {
        guard indexed.contains(target.file) else { return nil }
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        let file = root.appendingPathComponent(target.file).resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(base + "/"), FileManager.default.fileExists(atPath: file.path) else { return nil }
        return reveal || !isSafeToOpen(file) ? .reveal(file) : .open(file)
    }

    private static let passiveExtensions: Set<String> = ["doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "rtf", "odt", "ods", "odp"]
    /// Formats that can carry script or install configuration even though they look like text.
    private static let activeExtensions: Set<String> = ["html", "htm", "xhtml", "svg", "svgz", "xml", "plist", "mobileconfig", "jnlp", "webloc", "url", "terminal", "command", "webarchive"]

    /// Only passive documents open (text, source, PDF, images, office files); anything that could run or install, such as
    /// html, svg, scripts, executables or configuration profiles, is revealed in Finder instead.
    static func isSafeToOpen(_ file: URL) -> Bool {
        let ext = file.pathExtension.lowercased()
        guard !activeExtensions.contains(ext),
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isExecutableKey, .contentTypeKey]),
              values.isRegularFile == true, values.isExecutable != true,
              let type = values.contentType ?? UTType(filenameExtension: ext) else { return false }
        let risky: [UTType] = [.script, .executable, .application, .applicationBundle, .unixExecutable, .package,
                               .html, .svg, .xml, .propertyList, .internetLocation, .webArchive]
        guard !risky.contains(where: { type.conforms(to: $0) }) else { return false }
        return passiveExtensions.contains(ext) || ModelDocumentText.isDocument(file) || type.conforms(to: .image)
    }

    /// Reads the folder list and index off the main thread, then opens or reveals on it.
    @MainActor static func open(_ url: URL, home: URL, reveal: Bool) {
        guard let target = ModelFolderPrompt.target(url) else { return }
        Task {
            let chosen = await Task.detached(priority: .userInitiated) { () -> Action? in
                guard let folder = ModelSearchFolder.load(home: home).first(where: { $0.id == target.folder }) else { return nil }
                let indexed = ModelFolderIndex.indexedPaths(folder.id, home: home)
                return folder.withAccess { root in
                    ModelFolderCitation.action(for: target, root: root, indexed: indexed, reveal: reveal)
                } ?? nil
            }.value
            switch chosen {
            case .open(let file)?: NSWorkspace.shared.open(file)
            case .reveal(let file)?: NSWorkspace.shared.activateFileViewerSelecting([file])
            case nil: NSSound.beep()
            }
        }
    }
}

extension ModelChatTextView {
    /// Citation links open their source; https and mailto keep the default behaviour; every other scheme is ignored,
    /// since a model's reply can contain any link.
    override func clicked(onLink link: Any, at charIndex: Int) {
        guard let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)),
              let scheme = url.scheme?.lowercased(), ModelFolderCitation.clickableSchemes.contains(scheme) else {
            NSSound.beep()
            return
        }
        if scheme == ModelFolderPrompt.scheme {
            ModelFolderCitation.open(url, home: NoodlePaths.resolve().root, reveal: NSEvent.modifierFlags.contains(.option))
            return
        }
        super.clicked(onLink: link, at: charIndex)
    }
}
