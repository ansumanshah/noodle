import Foundation

/// Where the app runs from. Setup bakes the engine's path into a LaunchAgent and links,
/// so a path that goes away (a mounted disk image, a Gatekeeper translocation) breaks Noodle later.
public enum InstallLocation {
    /// A disk image mounts read-only under /Volumes; an app on a writable external drive stays put, so it is fine.
    public static func isTemporary(_ path: String, readOnly: (String) -> Bool = isOnReadOnlyVolume) -> Bool {
        path.contains("/AppTranslocation/") || (path.hasPrefix("/Volumes/") && readOnly(path))
    }

    public static func isOnReadOnlyVolume(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
    }

    public static let advice = String(localized: "Drag Noodle into your Applications folder, then open it from there.")
}
