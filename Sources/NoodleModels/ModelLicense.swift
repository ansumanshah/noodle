import Foundation

/// The license a catalog model's weights come under, from its SPDX identifier.
public struct ModelLicense: Codable, Equatable, Sendable {
    /// "Apache-2.0", or a "LicenseRef-" identifier for one that is not a standard open-source license.
    public let id: String
    /// Where the full text is.
    public let url: URL?

    public init(id: String, url: URL?) {
        self.id = id
        self.url = url
    }

    public static let ltx = "LicenseRef-LTX-2-Community"
    public static let lfm = "LicenseRef-LFM-Open-1.0"

    public var name: String {
        switch id {
        case Self.ltx: "LTX-2 Community License"
        case Self.lfm: "LFM Open License 1.0"
        case let id where id.hasPrefix("LicenseRef-"): id.dropFirst("LicenseRef-".count).replacingOccurrences(of: "-", with: " ")
        default: id.replacingOccurrences(of: "-", with: " ")
        }
    }

    /// Whether the license limits who may use the model or for what, so it is worth stopping for before a download.
    public var isRestricted: Bool { id.hasPrefix("LicenseRef-") }

    /// The main limit in plain words; nil for an open-source license. The license text is what counts.
    public var limit: String? {
        guard isRestricted else { return nil }
        // The opening paragraph, sections 1.6, 2.1 and 2.2, and Attachment A of LICENSE.md at the pinned revision.
        if id == Self.ltx {
            return "Organizations with $10 million or more in yearly revenue, counting affiliates, need a paid license from Lightricks for anything beyond personal use, testing and research. Limits on use apply to everyone. Downloading it means you accept the license."
        }
        // Sections 1 (Threshold, Commercial Use) and 5 of LICENSE at the pinned revision.
        if id == Self.lfm {
            return "Organizations with $10 million or more in yearly revenue may not use it commercially. Below that, commercial use is allowed. Downloading it means you accept the license."
        }
        return "This license limits how the model may be used. Read it first."
    }
}
