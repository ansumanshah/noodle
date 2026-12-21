import Foundation

extension DataFolderMove {
    public enum Failure: Error, Equatable, LocalizedError {
        case sourceMissing(String), sameFolder, insideSource, targetNotEmpty(String), unsupportedVolume(String)
        case notEnoughSpace(need: Int64, free: Int64), pathTooLong(String), inUse([Int32])
        case copyFailed(String), verifyFailed(String), switchFailed(String), startFailed(String), cancelled, changedDuringCopy([Int32])

        public var errorDescription: String? {
            switch self {
            case .sourceMissing(let p): DataLocation.missingMessage(URL(fileURLWithPath: p))
            case .sameFolder: "That is already Noodle's data folder."
            case .insideSource: "The new folder cannot be inside the current data folder."
            case .targetNotEmpty(let p): "\(p) is not empty. Choose a new or empty folder."
            case .unsupportedVolume(let why): "That disk cannot hold Noodle's data: \(why). Use a local APFS disk."
            case .notEnoughSpace(let need, let free): "Not enough free space: need \(Self.gb(need)), the disk has \(Self.gb(free))."
            case .pathTooLong(let p): "The folder path is too long for Noodle's socket (\(p)). Choose a shorter path."
            case .inUse(let pids) where pids.isEmpty: "Noodle is still running from the data folder. Quit it and try again."
            case .inUse(let pids): "Other programs still use the data folder (process \(pids.map(String.init).joined(separator: ", "))). Quit them and try again."
            case .copyFailed(let why): "Copying failed, nothing changed: \(why)"
            case .verifyFailed(let why): "The copy did not match the original, nothing changed: \(why)"
            case .switchFailed(let why): "Could not save the new location, nothing changed: \(why)"
            case .startFailed(let why): "Noodle did not start from the new folder, so it went back to the old one: \(why)"
            case .cancelled: "The move was stopped, nothing changed."
            case .changedDuringCopy(let pids): "Another program (process \(pids.map(String.init).joined(separator: ", "))) opened the data folder during the copy, so nothing changed. Quit it and try again."
            }
        }
        static func gb(_ n: Int64) -> String { String(format: "%.1f GB", Double(n) / Double(1 << 30)) }
    }
}
