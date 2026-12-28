import AppKit
import Darwin
import Foundation
import NoodleCore
import NoodleRunners
import NoodleVM
@preconcurrency import Virtualization

// noodle-runner-vm: the macOS side of throwaway runner VMs (ADR 0036).
//   run --base B --clone C     boot a clone of B, hand the JIT config on stdin to the guest, delete C afterwards
//   prepare --base B --share S boot B itself in a window, with S shared read-only, to install the guest agent
//   agent                      inside the guest: take one job from the host, then exit

private let bootTimeout: TimeInterval = 240

@MainActor private final class MacRun: NSObject, @preconcurrency VZVirtioSocketListenerDelegate, @preconcurrency VZVirtualMachineDelegate {
    var machine: VZVirtualMachine?
    var connection: VZVirtioSocketConnection?
    var jit = ""
    var cleanUp: () -> Void = {}
    var finishing = false

    func finish(_ code: Int32, _ why: String? = nil) {
        guard !finishing else { return }
        finishing = true
        if let why { FileHandle.standardError.write(Data("noodle-runner-vm: \(why)\n".utf8)) }
        let done: @MainActor @Sendable () -> Void = { self.cleanUp(); exit(code) }
        // Virtualization may never answer a stop; the clone and the guest slot must still be freed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { MainActor.assumeIsolated { done() } }
        // Nothing in a clone is worth a clean shutdown: it is deleted next.
        if let machine, machine.canStop { machine.stop { _ in MainActor.assumeIsolated { done() } } } else { done() }
    }

    func listener(_ listener: VZVirtioSocketListener, shouldAcceptNewConnection connection: VZVirtioSocketConnection,
                  from device: VZVirtioSocketDevice) -> Bool {
        guard self.connection == nil else { return false }  // one job per VM
        self.connection = connection
        let fd = connection.fileDescriptor, config = jit
        jit = ""
        Thread.detachNewThread {
            let status = RunnerVMWire.relay(fd: fd, jit: config, output: STDOUT_FILENO)
            Task { @MainActor in self.finish(status ?? 1, status == nil ? "the guest closed the connection before the job ended" : nil) }
        }
        return true
    }

    func guestDidStop(_ virtualMachine: VZVirtualMachine) { finish(1, "the guest shut down") }
    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: any Error) { finish(1, "VM stopped: \(error.localizedDescription)") }
}

@MainActor func macRun(base: URL, clone: URL) -> Never {
    signal(SIGPIPE, SIG_IGN)
    guard let jit = readLine(), !jit.isEmpty else { fail("no JIT config on stdin") }
    let run = MacRun()
    run.jit = jit
    var sources: [DispatchSourceSignal] = []
    do {
        let machine = try RunnerVM.machine(base)
        let lock = try RunnerVM.clone(base: base, to: clone)
        run.cleanUp = { try? FileManager.default.removeItem(at: clone); DataFolderCopy.unlock(lock) }
        print("noodle: \(clone.lastPathComponent) is a clone of \(base.lastPathComponent), macOS \(machine.osVersion) (\(machine.osBuild))")
        fflush(stdout)
        let config = try macGuestConfiguration(clone, machine, identifier: VZMacMachineIdentifier(), address: .randomLocallyAdministered())
        try config.validate()
        let vm = VZVirtualMachine(configuration: config)
        run.machine = vm
        vm.delegate = run
        let listener = VZVirtioSocketListener()
        listener.delegate = run
        (vm.socketDevices.first as? VZVirtioSocketDevice)?.setSocketListener(listener, forPort: RunnerVM.port)
    } catch {
        run.cleanUp()
        fail(error.localizedDescription)
    }
    for sig in [SIGTERM, SIGINT] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { run.finish(0, "stopped") } }
        source.resume()
        sources.append(source)
    }
    // The helper keeps stdin open for as long as it lives, so end of file means it is gone.
    Thread.detachNewThread {
        while readLine() != nil {}
        Task { @MainActor in run.finish(1, "the runner helper is gone") }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + bootTimeout) {
        MainActor.assumeIsolated {
            if run.connection == nil {
                run.finish(1, "the guest agent did not connect in \(Int(bootTimeout)) s; run `noodle runners macos-vm prepare` and turn on automatic login")
            }
        }
    }
    run.machine?.start { result in
        MainActor.assumeIsolated {
            switch result {
            case .success: print("noodle: VM started"); fflush(stdout)
            case .failure(let error): run.finish(1, "cannot start the VM: \(error.localizedDescription)")
            }
        }
    }
    withExtendedLifetime((run, sources)) { dispatchMain() }
}

@MainActor private final class MacPrepare: NSObject, @preconcurrency VZVirtualMachineDelegate {
    func guestDidStop(_ virtualMachine: VZVirtualMachine) { exit(0) }
    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: any Error) { fail(error.localizedDescription) }
}

@MainActor func macPrepare(base: URL, share: URL) -> Never {
    // This is the base itself: a Ctrl-C or a closed terminal must not cut its power mid-write.
    signal(SIGINT, SIG_IGN); signal(SIGHUP, SIG_IGN)
    let delegate = MacPrepare()
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    do {
        try RunnerVM.check(base: base)
        guard let lock = RunnerVM.lock(base) else { fail("the base machine is running") }
        let machine = try RunnerVM.machine(base)
        guard let identifier = VZMacMachineIdentifier(dataRepresentation: machine.machineIdentifier) else { fail("bad machine identifier") }
        let config = try macGuestConfiguration(base, machine, identifier: identifier,
                                          address: machine.macAddress.flatMap(VZMACAddress.init(string:)) ?? .randomLocallyAdministered())
        let device = VZVirtioFileSystemDeviceConfiguration(tag: VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag)
        device.share = VZSingleDirectoryShare(directory: VZSharedDirectory(url: share, readOnly: true))
        config.directorySharingDevices = [device]
        try config.validate()
        let vm = VZVirtualMachine(configuration: config)
        vm.delegate = delegate
        let view = VZVirtualMachineView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        view.virtualMachine = vm
        view.capturesSystemKeys = true
        // Not closable: closing would cut the power. The window goes when the guest shuts down.
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Prepare runner base: shut macOS down when done"
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        vm.start { result in if case .failure(let error) = result { fail(error.localizedDescription) } }
        app.activate()
        withExtendedLifetime((delegate, vm, lock)) { app.run() }
    } catch { fail(error.localizedDescription) }
    exit(0)
}

/// Inside the guest, started at login. A base booted any other way has no listener, and this just gives up.
func macAgent() -> Never {
    signal(SIGPIPE, SIG_IGN)
    var address = sockaddr_vm()
    address.svm_len = UInt8(MemoryLayout<sockaddr_vm>.size)
    address.svm_family = sa_family_t(AF_VSOCK)
    address.svm_cid = UInt32(VMADDR_CID_HOST)
    address.svm_port = RunnerVM.port
    for _ in 0..<60 {
        let fd = socket(AF_VSOCK, SOCK_STREAM, 0)
        guard fd >= 0 else { fail("no vsock: \(String(cString: strerror(errno)))") }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_vm>.size)) }
        }
        if connected == 0 {
            RunnerVMWire.serve(fd: fd, runner: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("actions-runner/run.sh"),
                               environment: ProcessInfo.processInfo.environment)
            close(fd)
            exit(0)
        }
        close(fd)
        sleep(1)
    }
    exit(0)
}
