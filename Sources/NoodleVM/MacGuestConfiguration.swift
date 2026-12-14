import Foundation
import NoodleCore
import Virtualization

/// The hardware of a macOS machine outside the app, mirroring the app's `MacMachineConfiguration` so a machine
/// installed there boots here. The caller picks identity and network address (a clone needs its own), adds any shares
/// and calls `validate()`.
public func macGuestConfiguration(_ directory: URL, _ profile: MacGuestProfile, identifier: VZMacMachineIdentifier,
                                  address: VZMACAddress) throws -> VZVirtualMachineConfiguration {
    func refuse(_ why: String) -> NSError { NSError(domain: "noodle.mac-guest", code: 1, userInfo: [NSLocalizedDescriptionKey: why]) }
    guard profile.memory <= ProcessInfo.processInfo.physicalMemory / 2 else { throw refuse("this macOS machine wants more than half of this Mac's memory") }
    guard let hardware = VZMacHardwareModel(dataRepresentation: profile.hardwareModel), hardware.isSupported else {
        throw refuse("this macOS machine's saved hardware is incompatible with this Mac")
    }
    let platform = VZMacPlatformConfiguration()
    platform.hardwareModel = hardware
    platform.machineIdentifier = identifier
    platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: directory.appendingPathComponent("AuxiliaryStorage"))
    let config = VZVirtualMachineConfiguration()
    config.platform = platform
    config.bootLoader = VZMacOSBootLoader()
    config.cpuCount = profile.cpus
    config.memorySize = profile.memory
    config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(
        url: directory.appendingPathComponent("Disk.img"), readOnly: false))]
    let network = VZVirtioNetworkDeviceConfiguration()
    network.attachment = VZNATNetworkDeviceAttachment()
    network.macAddress = address
    config.networkDevices = [network]
    let graphics = VZMacGraphicsDeviceConfiguration()
    graphics.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: 1440, heightInPixels: 900, pixelsPerInch: 110)]
    config.graphicsDevices = [graphics]
    config.keyboards = [VZMacKeyboardConfiguration()]
    config.pointingDevices = [VZMacTrackpadConfiguration()]
    config.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]
    config.socketDevices = [VZVirtioSocketDeviceConfiguration()]
    config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
    return config
}
