import Carbon.HIToolbox
import Foundation

/// The launcher's global shortcut as saved in settings: Carbon key code and modifiers, plus the key's name.
struct LauncherShortcut: Equatable {
    var enabled = true
    var keyCode = UInt32(kVK_Space)
    var modifiers = UInt32(controlKey | optionKey)
    var keyName = "Space"

    static let defaultsKey = "launcherShortcut"

    var encoded: String { "\(enabled ? 1 : 0),\(keyCode),\(modifiers),\(keyName)" }

    init() {}

    init(enabled: Bool = true, keyCode: UInt32, modifiers: UInt32, keyName: String) {
        (self.enabled, self.keyCode, self.modifiers, self.keyName) = (enabled, keyCode, modifiers, keyName)
    }

    /// Nil for anything not written by `encoded`. The key name comes last because it may itself be a comma.
    init?(encoded: String) {
        let parts = encoded.split(separator: ",", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, ["0", "1"].contains(parts[0]), let code = UInt32(parts[1]),
              let mods = UInt32(parts[2]), !parts[3].isEmpty else { return nil }
        self.init(enabled: parts[0] == "1", keyCode: code, modifiers: mods, keyName: parts[3])
    }

    static func load(_ defaults: UserDefaults = .standard) -> LauncherShortcut {
        if let saved = defaults.string(forKey: defaultsKey).flatMap(LauncherShortcut.init(encoded:)) { return saved }
        var shortcut = LauncherShortcut()
        // Whoever switched off the old open-chat shortcut on these keys stays switched off.
        shortcut.enabled = defaults.object(forKey: "quickAskHotKey") as? Bool ?? true
        return shortcut
    }

    func save(_ defaults: UserDefaults = .standard) { defaults.set(encoded, forKey: Self.defaultsKey) }

    var display: String {
        let symbols: [(Int, String)] = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return symbols.filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + keyName
    }
}
