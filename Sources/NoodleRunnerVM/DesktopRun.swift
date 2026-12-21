import Foundation
import NoodleCore
import NoodleVM
import Virtualization

// `noodle-runner-vm mac-run --dir X.noodlemac [--name N]`: boots a macOS machine with no window, for agents (ADR 0035).
// The folder is the app's own format (Machine.json, Disk.img, AuxiliaryStorage, Lock), so a clone of the app's machine
// runs here as is. The guest's desktop helper is served at $NOODLE_HOME/computer/<name>.sock; nothing else is exposed.

private final class MacVM: NSObject, VZVirtualMachineDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "noodle.machine.mac", qos: .userInitiated)
    var vm: VZVirtualMachine?

    func guestDidStop(_ virtualMachine: VZVirtualMachine) { DesktopHost.finish(0) }
    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        FileHandle.standardError.write(Data("noodle-runner-vm: macOS machine stopped: \(error)\n".utf8))
        DesktopHost.finish(1)
    }

    func dial(_ port: UInt32, _ done: @escaping @Sendable (Int32?) -> Void) {
        queue.async { [self] in
            guard let device = vm?.socketDevices.first as? VZVirtioSocketDevice, vm?.state == .running else { done(nil); return }
            device.connect(toPort: port) { result in
                guard case .success(let connection) = result else { done(nil); return }
                let fd = dup(connection.fileDescriptor)
                connection.close()
                done(fd >= 0 ? fd : nil)
            }
        }
    }
}

/// The shared macOS guest hardware (NoodleVM), with the folder's own identity, and its saved address or a fresh one.
private func macConfiguration(_ dir: URL, _ profile: MacGuestProfile) throws -> VZVirtualMachineConfiguration {
    guard let identifier = VZMacMachineIdentifier(dataRepresentation: profile.machineIdentifier) else {
        throw NSError(domain: "noodle.mac-guest", code: 2, userInfo: [NSLocalizedDescriptionKey: "this macOS machine's saved identity is unreadable"])
    }
    let address = profile.macAddress.flatMap(VZMACAddress.init(string:)) ?? .randomLocallyAdministered()
    let c = try macGuestConfiguration(dir, profile, identifier: identifier, address: address)
    try c.validate()
    return c
}

func macDesktopRun(_ arguments: [String]) -> Never {
    var options: [String: String] = [:]
    var rest = arguments[...]
    while let flag = rest.popFirst() {
        guard flag.hasPrefix("--"), let value = rest.popFirst() else { fail("usage: noodle-runner-vm mac-run --dir X.noodlemac [--name N]") }
        options[String(flag.dropFirst(2))] = value
    }
    guard let path = options["dir"] else { fail("usage: noodle-runner-vm mac-run --dir X.noodlemac [--name N]") }
    let dir = URL(fileURLWithPath: path, isDirectory: true)
    let name = options["name"] ?? dir.deletingPathExtension().lastPathComponent
    guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || "-_".contains($0) }) else {
        fail("--name takes letters, digits, - and _ (got \(name))")
    }
    let profile: MacGuestProfile
    do { profile = try MacGuestProfile.load(dir) } catch {
        fail("cannot read \(dir.path)/Machine.json: \(error)")
    }
    // A suspended machine resumes from its saved memory; a cold boot on that disk would corrupt the saved state.
    for saved in ["SavedState.vzvmsave", ".restore-ready"] where FileManager.default.fileExists(atPath: dir.appendingPathComponent(saved).path) {
        fail("this macOS machine is suspended (\(saved)); resume and shut it down in Noodle first")
    }
    // The app takes the same lock, so the app and this helper never start one disk twice.
    let lock = open(dir.appendingPathComponent("Lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { fail("this macOS machine is already running") }

    let home = ProcessInfo.processInfo.environment["NOODLE_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".noodle")
    let sockets = home.appendingPathComponent("computer", isDirectory: true)
    mkdir(sockets.path, 0o700)
    chmod(sockets.path, 0o700)
    DesktopHost.socketPath = sockets.appendingPathComponent("\(name).sock").path
    unlink(DesktopHost.socketPath)

    let machine = MacVM()
    signal(SIGPIPE, SIG_IGN)
    machine.queue.async {
        do {
            let vm = VZVirtualMachine(configuration: try macConfiguration(dir, profile), queue: machine.queue)
            vm.delegate = machine
            machine.vm = vm
            vm.start { result in
                if case .failure(let error) = result { fail("start failed: \(error)") }
                serveDesktop(path: DesktopHost.socketPath) { port, done in machine.dial(port, done) }
                print("noodle-runner-vm: \(name) running; desktop helper at \(DesktopHost.socketPath)")
            }
        } catch { fail("\(error)") }
    }
    // SIGTERM asks macOS to shut down; a second SIGTERM, or 60 s without one finishing, stops it hard.
    signal(SIGTERM, SIG_IGN)
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: machine.queue)
    var asked = false
    term.setEventHandler {
        guard let vm = machine.vm else { DesktopHost.finish(0) }
        if !asked, vm.canRequestStop, (try? vm.requestStop()) != nil {
            asked = true
            machine.queue.asyncAfter(deadline: .now() + 60) { machine.vm?.stop { _ in DesktopHost.finish(0) } }
        } else {
            vm.stop { _ in DesktopHost.finish(0) }
        }
    }
    term.resume()
    // Swift may release `term` after its last use, which would silently drop the SIGTERM handler.
    withExtendedLifetime(term) { dispatchMain() }
}
