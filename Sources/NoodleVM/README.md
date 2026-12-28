# NoodleVM

One Linux VM on Virtualization.framework, with vsock, shared folders and idle sleep. It knows nothing about containers: the engine above it speaks the guest protocol over the sockets this module opens.

## What it does

- `VMController` (an actor) boots the VM on demand (`ensureRunning()`), opens vsock connections to guest listeners (`connect(port:)`), accepts guest-initiated ones (`setGuestListener(port:handler:)`), and sleeps the VM after `idleSleepSeconds` with no work (`sleepIfIdle()`, `sleepNow()`).
- `VirtualMachineHost` builds the `VZVirtualMachineConfiguration`: direct kernel boot, initramfs, the ext4 data disk, virtiofs shares, the memory balloon and Rosetta.
- `Ext4Formatter` creates the data disk with the bundled `mke2fs`. `GuestKernelArguments` builds the kernel command line. `StartRetry` and `VMShutdown` bound boot retries and shutdown.
- `DiskRepair` (in NoodleCore) runs before a boot when the disk's superblock records errors or is gone, and once more when the guest powers off before it is ready.
- `VMHooks` lets the caller observe state changes without this module depending on the engine.

## Use

```swift
import NoodleCore
import NoodleVM

let vm = VMController(paths: NoodlePaths(root: home), settings: VMSettings(cpus: 2, memoryMiB: 2048))
try await vm.ensureRunning()
let fd = try await vm.connect(port: NoodleWire.controlPort)   // a vsock file descriptor
```

The resources directory (`NoodlePaths(root:resources:)` or `NOODLE_RESOURCES`) must hold `vmlinux`, `initramfs.cpio.gz`, `mke2fs`, `e2fsck` and `tune2fs` (see `scripts/stage-resources.sh`). The process needs the `com.apple.security.virtualization` entitlement.

## Numbers

Release build, Mac mini M4, [`tests/wake.sh`](../../tests/wake.sh), p50 of 10 cold wakes: a `docker run` after sleep took 139.8 ms at 4 GiB and 154.9 ms at 8 GiB on bridge. Measured the same way before the wake work, the bridge p50 was 591.1 ms. The VM helper with the bench workload used 103.9 MB.

## Dependencies

`NoodleCore` for `NoodlePaths`, `VMSettings` and port numbers. System frameworks: Virtualization, os.

## Tests

In `tests/NoodleEngineTests`: `BootConsoleCaptureTests`, `Ext4Tests`, `GuestKernelArgumentsTests`, `StartRetryTests`, `VMShutdownTests`, `MemoryReclaimTests`. Real boots run in `tests/e2e.sh` and `tests/wake.sh`.

## Boundary notes

`VMController` takes `NoodlePaths` and `VMSettings`, so it assumes Noodle's home layout. Taking a kernel URL, an initramfs URL and a disk URL instead would let it boot any Linux image; that change is planned before the module is published on its own.
