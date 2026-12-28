# ADR 0026: Freed Linux disk space returns to the Mac

Status: accepted

## Context

`~/.noodle/data.img` is a 64 GiB sparse file holding the guest's ext4 disk. It only grew. On 2026-12-06 it used 18.9 GB on a Mac with 31 GB free, and after `docker image prune -a` removed every image it still used 18.9 GB. ext4 marks freed blocks free in its own bitmaps, but the host keeps the bytes until the guest sends a discard for them.

What was already in place, measured in the guest:

- The disk is a `VZVirtioBlockDeviceConfiguration` over a `VZDiskImageStorageDeviceAttachment` on a raw image. Virtualization.framework offers discard on it without any option: `/sys/block/vda/queue/discard_max_bytes` reads 68719476736 and `discard_granularity` 512.
- ext4 is mounted `rw,noatime`, with no `discard` option, and nothing called `FITRIM`. That was the whole gap.
- `mke2fs -E nodiscard` only skips the discard pass while formatting a new, empty image. It has no effect on a mounted disk and stays.

## Decision

- New guest op `trim` ([protocol.md](../architecture/protocol.md)): `syncfs`, then `FITRIM` over the whole data disk, in a forked job. The sync matters: blocks freed in the open journal transaction cannot be discarded, and without it a trim right after `docker rmi` freed nothing.
- **After a removal.** Two seconds after the last container, volume or image layer removal the host sends `trim` to each connected guest. The delay coalesces a prune or a `run --rm` loop into one trim, so no trim lands on the path the run targets measure. It is armed only by a removal. Noodle's own commands that delete guest data (`noodle runners cache clear`, `noodle runners clean`, the image check of ADR 0027) go through the same Docker removals, so they are covered. A removal made while the VM sleeps boots it after the same delay, applies and trims (changed 2026-12-26): people clean up when nothing runs, and waiting for the next container had kept 5.6 GB on a Mac with no images left. The privileged containers VM still waits for its next boot or for `noodle disk reclaim`.
- **Quiet window.** The host also sends `trim` after each `balloon_hint`, so about 20 seconds after the last API call or container start or exit (ADR 0021). This catches files deleted inside a running container, which never pass through the Docker API. This trim neither marks activity nor boots a sleeping VM. The one after a removal boots the main VM only when removals wait for it, and the trim a boot arms never boots again, so a removal that stops the VM cannot loop.
- **On demand.** `noodle disk reclaim [--json]` calls `POST /noodle/disk/reclaim`. It boots the main VM if it sleeps, and the privileged containers VM only when removals wait for it, applies waiting removals first, and reports how many bytes `data.img` gave back (`st_blocks` before and after).
- The engine mount stays without `discard`. Linux machines are the opposite case: PID 1 hands over to the distro, so there is no agent to send `trim` to, and no start-latency target on their delete path. They mount with `discard`.

## Consequences

- `tests/disk-reclaim.sh`: with `python:3.13-slim` pulled, `data.img` held 214 MiB; after `docker rmi` still 214 MiB; after `noodle disk reclaim` 63 MiB (base 62 MiB), and a 32 MiB volume file kept its checksum. `DISK_AUTO=1` shows the same drop with no command, from the quiet-window trim.
- Space comes back about 2 seconds after `docker rm`, `rmi`, `volume rm` or a prune (`disk-shrinks-after-removing-a-container` in `tests/e2e/engine.sh`), and about 20 seconds after the Mac goes quiet for deletes made inside a container. A script that deletes and at once measures `data.img` should call `noodle disk reclaim`.
- ext4 remembers which block groups were trimmed since mount, so a repeat trim with nothing freed costs one pass over 512 group descriptors. Measured on the development Mac (M4, macOS 27.2) with a throwaway home: the first trim after boot of an empty 64 GiB disk took 35 ms, a repeat with nothing freed 14 ms, a trim after deleting every other file of 4096 one-MiB files 145 ms (2.5 GB discarded, `data.img` 4127 MiB to 2079 MiB), and a trim after removing the 4 GiB volume 68 ms. Twenty `docker run --rm alpine true` through the CLI had a p50 of 24 ms before and 20 ms while that last trim ran, so no cost showed. A disk tens of GB full with small scattered free extents was not measured.
- A disk that was already large before this release shrinks on the first quiet window after the update, or at the first `noodle disk reclaim`.
- Clean Up in the app's Overview calls the same route after its prunes.
- Linux machines mount their root with `discard` from their next start, so a deleted file leaves `disk.img` at the next journal commit (`alp-disk-shrinks-after-delete` in `tests/machines.sh`). Space freed before that start stays until someone runs `fstrim /` inside the machine.

## Alternatives considered

1. **Mount with `-o discard`.** One line, and space returns at once. Every delete then sends discards at journal commit, on the path the `run --rm` targets measure (2 ms), and each one is a hole punch in APFS. Batched trim in a quiet window costs nothing on that path.
2. **`FITRIM` after `balloon_hint` plus a command.** Chosen.
3. **Trim right after each removal, with no delay.** A `run --rm` loop would fork a guest trim job per container, on the path the run targets measure. The 2-second coalesced trim gives the same result to a person.
4. **Trim only on demand.** The file would keep growing for anyone who never learns the command.
5. **Punching holes from the host by reading ext4's bitmaps.** Unsafe while the guest has the disk mounted.
