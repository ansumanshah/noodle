import Foundation
import Virtualization

/// The guest's hardware. A saved state only restores onto the configuration that saved it.
/// Save support is checked only when saving, so a Mac that can't suspend can still start its machine.
enum MacMachineConfiguration {
    @MainActor static func make(files: MacMachineFiles, profile: MacMachineProfile) throws -> VZVirtualMachineConfiguration {
        guard profile.memory <= ProcessInfo.processInfo.physicalMemory / 2 else {
            throw MacMachineError.insufficientMemory(profile.memory / MacMachineFiles.gib)
        }
        guard let hardware = VZMacHardwareModel(dataRepresentation: profile.hardwareModel), hardware.isSupported,
              let identifier = VZMacMachineIdentifier(dataRepresentation: profile.machineIdentifier) else {
            throw MacMachineError.invalidPlatform
        }
        let platform = VZMacPlatformConfiguration()
        platform.hardwareModel = hardware
        platform.machineIdentifier = identifier
        platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: files.auxiliaryStorage)

        let config = VZVirtualMachineConfiguration()
        config.platform = platform
        config.bootLoader = VZMacOSBootLoader()
        config.cpuCount = profile.cpus
        config.memorySize = profile.memory
        let storage = try VZDiskImageStorageDeviceAttachment(url: files.disk, readOnly: false)
        config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: storage)]
        let network = VZVirtioNetworkDeviceConfiguration()
        network.attachment = VZNATNetworkDeviceAttachment()
        if let address = profile.macAddress.flatMap(VZMACAddress.init(string:)) { network.macAddress = address }
        config.networkDevices = [network]
        let graphics = VZMacGraphicsDeviceConfiguration()
        graphics.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: 1440, heightInPixels: 900, pixelsPerInch: 110)]
        config.graphicsDevices = [graphics]
        // Guests before macOS 13 use the USB devices. Newer guests prefer the Mac devices.
        config.keyboards = [VZMacKeyboardConfiguration(), VZUSBKeyboardConfiguration()]
        config.pointingDevices = [VZMacTrackpadConfiguration(), VZUSBScreenCoordinatePointingDeviceConfiguration()]
        try config.validate()
        return config
    }
}
