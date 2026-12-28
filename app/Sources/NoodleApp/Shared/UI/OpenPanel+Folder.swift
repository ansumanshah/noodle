import AppKit

extension NSOpenPanel {
    /// Asks for one folder. Nil when the person cancels.
    static func folder(prompt: String? = nil, message: String? = nil, creating: Bool = false) -> URL? {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.allowsMultipleSelection) = (false, true, false)
        if creating { panel.canCreateDirectories = true }
        if let prompt { panel.prompt = prompt }
        if let message { panel.message = message }
        return panel.runModal() == .OK ? panel.url : nil
    }
}
