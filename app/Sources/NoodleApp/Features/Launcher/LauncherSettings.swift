import Carbon.HIToolbox
import SwiftUI

/// The launcher shortcut, shown in Appearance settings.
struct LauncherSettingsSection: View {
    @State private var shortcut = LauncherShortcut.load()
    @State private var conflict: LauncherHotKey.Conflict?
    @State private var monitor: Any?

    var body: some View {
        Section {
            Toggle(String(localized: "Ask a question from any app"), isOn: Binding(get: { shortcut.enabled }, set: {
                // Recording ends with the switch: a key pressed later would otherwise turn the launcher back on.
                if monitor != nil { stopRecording() }
                var next = shortcut
                next.enabled = $0
                use(next)
            }))
            HStack(spacing: Control.gap) {
                Text(String(localized: "Shortcut"))
                Spacer(minLength: Space.m)
                Text(monitor == nil ? shortcut.display : String(localized: "Press a shortcut, or Esc")).monospaced().foregroundStyle(.secondary)
                Button(monitor == nil ? String(localized: "Change…") : String(localized: "Cancel")) { if monitor == nil { record() } else { stopRecording() } }
                    .accessibilityLabel(String(localized: "Change launcher shortcut"))
            }
            .disabled(!shortcut.enabled)
        } header: { Text(String(localized: "Launcher")) } footer: {
            switch conflict {
            case .otherApp: Text("\(shortcut.display) is taken by another app. Pick another shortcut.").foregroundStyle(Status.warningInk)
            case .system: Text("macOS also uses \(shortcut.display). If the launcher does not open, pick another shortcut.").foregroundStyle(Status.warningInk)
            case nil: Text(String(localized: "Opens a small question box over whatever you are doing."))
            }
        }
        .onAppear { conflict = LauncherHotKey.conflict() }
        .onDisappear { if monitor != nil { stopRecording() } }
    }

    private func use(_ next: LauncherShortcut) {
        shortcut = next
        next.save()
        LauncherHotKey.apply()
        conflict = LauncherHotKey.conflict()
    }

    private func record() {
        LauncherHotKey.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags
            if event.keyCode == 53 { stopRecording(); return nil }
            // A global shortcut without one of these would swallow ordinary typing.
            guard !flags.isDisjoint(with: [.command, .control, .option]) else { return nil }
            var mods = 0
            if flags.contains(.control) { mods |= controlKey }
            if flags.contains(.option) { mods |= optionKey }
            if flags.contains(.shift) { mods |= shiftKey }
            if flags.contains(.command) { mods |= cmdKey }
            let name = event.keyCode == 49 ? "Space" : (event.charactersIgnoringModifiers ?? "").uppercased()
            let printable = name.unicodeScalars.allSatisfy { $0.value > 32 && !(0xF700...0xF8FF).contains($0.value) }
            let next = LauncherShortcut(keyCode: UInt32(event.keyCode), modifiers: UInt32(mods),
                                        keyName: printable && !name.isEmpty ? name : "Key \(event.keyCode)")
            stopRecording()
            // The keys already in use need no second registration.
            if next != shortcut { use(next) }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        LauncherHotKey.apply()
    }
}
