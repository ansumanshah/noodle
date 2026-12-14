# macOS Machines

In the packaged Noodle app, open **Machines → macOS**. Choose a compatible Apple restore image (`.ipsw`) and an APFS storage folder with at least 40 GiB free after saving the image. **Find Apple Restore Image** gets the compatible download link from Apple. An external APFS drive can hold both the download and the guest. The host needs Apple silicon, hardware virtualization, and macOS 26 or later to run Noodle.

**Install macOS** creates a `Noodle Mac.noodlemac` folder with a 64 GiB sparse disk. The guest starts with 4 CPUs and 4 GiB of RAM, raised to the restore image’s minimum if necessary. Noodle caps the guest at half the host’s RAM. After the install, choose **Start macOS** and finish Apple’s Setup Assistant in the embedded display. **Suspend** saves the running guest to disk and powers it off; the next **Resume macOS** continues where it was. **Shut Down** asks the guest to stop cleanly. Confirm inside the guest if macOS asks. Keep the VM folder to restart with the same disk and machine identity. **Open Existing** can reconnect it if the storage moves.

The private SwiftUI app hosts the guest with Apple’s Virtualization framework. The signed app carries the virtualization entitlement. The guest has NAT networking and its own disk and auxiliary storage. A disk lock prevents two app processes from starting the same guest. Noodle remembers one VM location under `NOODLE_HOME` and reads it when the macOS tab opens. Closing the display leaves a running guest alive. Quit and app updates require it to shut down first.

The Docker daemon and Linux Machines use their existing VM paths. The macOS guest has no host folder mounts. Noodle creates the guest from the user’s Apple restore image and stores that image separately from its app bundle. [Apple’s macOS VM documentation](https://developer.apple.com/documentation/virtualization/running-macos-in-a-virtual-machine-on-apple-silicon)

The sidebar shows one VM card at a time. The running VM comes first when the other is off. The pager lets you check either VM. When the Linux VM is off, its card shows the CPU and RAM configured for its next start and the current Docker context.

Noodle samples the Apple VM worker every two seconds while the VM runs and a main window is visible. It matches the worker to the guest disk and shows its host CPU use and physical memory footprint. CPU 100% represents one host core. Hide the sidebar to see the same readings in the macOS header. Readings disappear when the worker cannot be identified or sampled.

## Snapshots and undo

**Take Snapshot** clones the disk, auxiliary storage and `Machine.json` (hardware and machine identifiers) into `Snapshots/<id>/` inside the `.noodlemac` folder with `clonefile`, so it takes no extra space until the machine changes. A running guest is paused, its state saved into the snapshot, the files cloned, then resumed. **Restore** rolls back; a snapshot with saved state resumes from it. Restoring cuts off a running guest and drops everything since the snapshot. Each row shows the bytes only that snapshot holds.

Every start first takes an automatic snapshot, keeping only the last one; **Undo Last Run** restores it. Snapshot, restore and duplicate need APFS and say so on other volumes. Starting still works there, without undo.

Restore clones into `.restore-staging`, commits with one rename to `.restore-ready`, then renames the files into place. An interrupted restore is discarded before that rename and finished after it, the next time the machine is opened.

A saved state is loaded once: it is deleted before the resumed guest runs, because the disk moves on. It only resumes on the Mac and network address that wrote it (the address is now kept in `Machine.json`). If it can't resume, macOS boots fresh and Noodle says why.

## Storage

The disk is a 64 GiB sparse raw file; the page shows the bytes it really takes. **Duplicate** clones a powered-off machine into `Noodle Mac 2.noodlemac` with a new machine identifier and network address, and without saved state. After an install Noodle offers to delete the restore image. Disks, saved state and snapshots are excluded from Time Machine backups.

Apple's restore image sets the smallest guest: macOS 27.2.1 is a 25.6 GB download and there is no smaller official one.

## Verification

- `swift test --package-path app --filter 'MacMachineTests|NavigationDestinationTests'`: fixtures cover sparse allocation, destination conflicts, concurrent disk access, reopening a moved disk, snapshot naming, restore and its injected failure, the non-APFS refusal, duplicates, backup exclusion, and Linux/macOS navigation.
- `just app`, then inspect the bundle signature for `com.apple.security.virtualization`. Use a separate `NOODLE_HOME` and an Apple IPSW for the real install and boot. Confirm Setup Assistant in the embedded display, shut down, and start the same guest again.
- A real run on a Mac mini M4 (16 GiB, macOS 27.2) installed Apple's macOS 27.2.1 restore image (25,595,954,706 bytes), booted to Setup Assistant, shut down after the guest confirmations and restarted the same 4-vCPU, 4-GiB guest with the Docker engine off. Setup Assistant can need a step past the welcome screen before a shutdown request works. While the guest ran, the macOS page sampled 5% CPU and 4.07 GB of host physical memory. Switching pages kept the guest running.
- Booting Noodle's Linux VM inside a disposable macOS worker needs nested virtualization and has its own gate.
