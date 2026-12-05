import Foundation

extension SetupPlan {
    /// First-run choice for ports published without an address: "Only this Mac" writes `publish_address: 127.0.0.1`,
    /// "other devices on my network" (`lan`) leaves the key out so Docker's default of every interface stays.
    /// An existing key or an unreadable file is never touched. Returns whether it wrote the key.
    @discardableResult
    public static func applyPublishAddress(lan: Bool, settingsFile: URL) throws -> Bool {
        guard !lan else { return false }
        var object: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsFile) {
            guard let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
            object = parsed
        }
        guard object["publish_address"] == nil else { return false }
        object["publish_address"] = "127.0.0.1"
        try FileManager.default.createDirectory(at: settingsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: settingsFile, options: .atomic)
        return true
    }
}
