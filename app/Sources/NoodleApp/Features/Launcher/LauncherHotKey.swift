import AppKit
import Carbon.HIToolbox

/// Registers the launcher's global shortcut. Carbon hot keys need no Accessibility permission.
@MainActor enum LauncherHotKey {
    private static var ref: EventHotKeyRef?
    private static var handler: EventHandlerRef?

    enum Conflict: Equatable { case otherApp, system }

    /// Registers or releases the shortcut to match the setting. Safe to call repeatedly.
    static func apply(demo: Bool = AppEnvironment.shared.demo) {
        suspend()
        let shortcut = LauncherShortcut.load()
        guard shortcut.enabled, !demo else { return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { LauncherController.toggle() } }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        ref = register(shortcut, options: 0)
    }

    static func suspend() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }

    /// Why the saved shortcut may not reach Noodle. An exclusive registration is tried once, then the usual one
    /// returns: registering exclusively for good would lock out the menu bar copy during a relaunch.
    static func conflict(demo: Bool = AppEnvironment.shared.demo) -> Conflict? {
        let shortcut = LauncherShortcut.load()
        guard shortcut.enabled, !demo else { return nil }
        suspend()
        let probe = register(shortcut, options: OptionBits(kEventHotKeyExclusive))
        if let probe { UnregisterEventHotKey(probe) }
        apply(demo: demo)
        if probe == nil { return .otherApp }
        return usedBySystem(shortcut) ? .system : nil
    }

    private static func register(_ shortcut: LauncherShortcut, options: OptionBits) -> EventHotKeyRef? {
        var new: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: 0x4E_44_4C_51, id: 1),
                                         GetApplicationEventTarget(), options, &new)
        return status == noErr ? new : nil
    }

    /// macOS's own shortcuts (input sources, Spotlight) win without failing a registration.
    private static func usedBySystem(_ shortcut: LauncherShortcut) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let keys = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return keys.contains {
            ($0[kHISymbolicHotKeyEnabled as String] as? Bool) == true
                && ($0[kHISymbolicHotKeyCode as String] as? Int) == Int(shortcut.keyCode)
                && ($0[kHISymbolicHotKeyModifiers as String] as? Int) == Int(shortcut.modifiers)
        }
    }
}
