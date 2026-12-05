import Foundation

/// Where the app runs from. Setup bakes the engine's path into a LaunchAgent and links,
/// so a path that goes away (a mounted disk image, a Gatekeeper translocation) breaks Noodle later.
public enum InstallLocation {
    public static func isTemporary(_ path: String) -> Bool {
        path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }

    public static let advice = "Drag Noodle into your Applications folder, then open it from there."
}
