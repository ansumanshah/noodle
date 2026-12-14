import Foundation

/// VM disk images stay out of Time Machine: a large sparse file that changes on every run breaks backups.
public enum BackupExclusion {
    /// Sets the sticky exclusion attribute (no privileges needed). Best effort; a missing file is skipped.
    public static func exclude(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Disks an earlier release made without the attribute.
    public static func excludeExistingDisks(_ paths: NoodlePaths) {
        let machines = paths.root.appendingPathComponent("machines", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: machines.path)) ?? []
        for url in [paths.dataDisk, paths.workloadDisk] + names.map({ machines.appendingPathComponent($0).appendingPathComponent("disk.img") }) {
            exclude(url)
        }
    }
}
