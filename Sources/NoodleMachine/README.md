# NoodleMachine

Builds `noodle-machine`, a small helper that hosts one Linux machine VM per process. `noodle machine start` launches it, the process lives exactly as long as the machine, and `noodled` is not involved.

## What it does

- `run`: boots one VM on Virtualization.framework with the given kernel, initramfs, CPUs, memory, user and optional shared folder, holds an exclusive `flock` on the machine's `lock` file (that lock is what "running" means), and bridges each connection on the unix socket `<dir>/s` to NoodleGuest over vsock, byte for byte.
- `raw-run`: a standalone workload VM with no daemon state, host shares or persistent disk.

Threads, not an event loop, so nothing blocks a NIO loop.

## Use

```sh
noodle-machine run --dir ~/.noodle/machines/dev --kernel vmlinux --initramfs machine-initramfs.cpio.gz \
  --cpus 2 --memory 1024 --user dev --uid 501 --host dev
```

Normally the `noodle machine` commands start it for you.

## Numbers

From [`tests/machines.sh`](../../tests/machines.sh) (Mac mini M4, release build): each helper's physical footprint was about 3.8 MB with an idle guest, and a stopped machine has no process at all. `noodled` stayed at 3.7 MB idle, because it carries no machine code.

## Dependencies

None outside the system: Foundation, Virtualization, CryptoKit. It does not import `NoodleCore`; `RawWire.swift` holds its own copy of the small slice of the wire format it needs.

## Tests

`tests/machines.sh` boots real machines (create, start, stop, share, restart). There are no unit tests for the helper itself yet.
