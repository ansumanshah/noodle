import Foundation

/// The app's `Machine.json` for a macOS machine, as other processes read it. The folder also holds `Disk.img` and
/// `AuxiliaryStorage`.
public struct MacGuestProfile: Decodable, Sendable {
    public let osVersion: String
    public let osBuild: String
    public let cpus: Int
    public let memory: UInt64
    public let hardwareModel: Data
    public let machineIdentifier: Data
    public let macAddress: String?

    public static func load(_ directory: URL) throws -> MacGuestProfile {
        try JSONDecoder().decode(MacGuestProfile.self, from: Data(contentsOf: directory.appendingPathComponent("Machine.json")))
    }
}
