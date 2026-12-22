import Foundation

/// How the Mac's disk compares file names: APFS ignores case with full Unicode folding, so `.hu\u{17F}ky` (long s) opens
/// `.husky` and `make\u{FB01}le` (one-character fi) opens `makefile`. Plain `lowercased()` keeps both different.
public enum DiskName {
    public static func folded(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.uppercased().lowercased()
    }
}
