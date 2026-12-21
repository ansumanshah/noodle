# ADR 0030: One copy of each image layer, on the VM disk

Status: accepted, implemented.

## Context

Noodle keeps every layer twice. The registry blob (usually gzip) stays in `~/.noodle/blobs/sha256/` on the Mac, and the guest unpacks it into `/var/lib/noodle/layers/verified-v1/<digest>/published/root` on `data.img`. Nothing deletes the Mac blob after the unpack, because it is the source for every later reader: a re-send when the guest lacks a layer (`Engine+GuestImages.swift` `unpackLayerOnce`), `docker save`, push, classic builds, BuildKit base images, the workload VM and `noodle scan`. On this Mac the blob store alone is 534 MB for 30 blobs.

Dropping the compressed copy and packing layers again on demand is the obvious fix, but a fresh pack gets a new compressed digest, so pushing an unchanged image uploads every layer again and the pushed manifest digest changes.

## Decision

The unpacked layer on the VM disk is the only copy. The Mac blob is deleted once the guest has verified and published a layer and can give back its exact tar.

1. **The guest records a tar index while it unpacks.** For each tar entry: the raw header blocks as they arrived (including PAX and GNU long-name blocks), the entry's path in the unpacked tree and its size, then the raw padding and the end-of-archive bytes. File contents are not stored; they come from the unpacked tree. The index sits beside `published/root` as `published/tar-index` and is published in the same rename as the layer.
2. **The guest streams the exact tar back** (`layer_get`, see `docs/architecture/protocol.md`): headers and padding from the index, contents from the tree. It hashes the stream as it goes and fails the stream if the result is not the layer's diff ID. A layer is never given out in a form that does not match its ID.
3. **A layer whose blob could not be made again, or that the index cannot reproduce, keeps its Mac blob.** A blob can be made again when it is a plain tar (its digest is its diff ID, so the VM's exact tar is the blob) or when it was pulled (download it again). A compressed layer made here, such as one from an OCI archive load, stays on the Mac. For the index the guest says so in the unpack reply (`exact: false`). Cases: the same path written twice in one layer, a file changed after unpack (detected by the diff ID check, then the layer is marked), and layers unpacked before this change (no index). Nothing is deleted on a guess.
4. **The Mac blob goes only after the reply says `exact: true`, the catalog records the layer as VM-only (`vmOnly`) and nothing pins the blob.** The catalog is written first, so a crash leaves a spare blob, never a missing one. The image record keeps the compressed digest, size and media type, and for pulled layers the repository it came from (`source`; older records fall back to the repository of a repo digest).
5. **Readers get the layer back without a second copy staying:** `docker save` writes the VM's exact tar as `layer.tar`, which is what Docker writes. The workload VM unpacks the main VM's tar (`unpack_layer` with `from_tar`). Readers of the Mac blob store (build bases, `noodle scan`, `noodle debug run`, a native build's import of base layers) restore the blobs first: the VM's tar for a plain-tar layer, a download for a pulled one. Restored blobs are pinned for a lease (10 minutes, one hour for builds) and then deleted again.
6. **Push keeps digests stable.** For each layer: a `HEAD` for the original compressed digest; if missing, a cross-repository mount from the recorded source repository on the same registry; only if both fail, download the original blob again and upload it, so the digest still does not change. A plain-tar layer is compressed as before. Pushing an unchanged pulled image back to its registry uploads no layer.
7. **A layer missing from the guest is pulled again** from its recorded source by its original digest. A layer with no source (built, loaded or imported here) that is missing fails with an error naming the layer and telling the user to build or load the image again.

8. **Homes from before this change catch up lazily.** After the main VM boots, the engine asks it about every layer that still has a Mac blob that could be made again. A pulled layer is offered only if one HEAD request shows a registry it came from still serves the blob; otherwise, or when the registry cannot be reached, it keeps its Mac blob for good. Layers the VM holds without an index are unpacked again from that blob, one at a time; the guest adds the index to the verified bundle, and the blob goes through step 4. A layer whose image was removed meanwhile is skipped. Each layer is offered once, ever (`layer-migration.json` beside the catalog), and a failed unpack counts; only the VM stopping leaves the rest for the next boot. Freed blocks go back to the Mac with a trim afterwards.
9. **An unchanged pulled image pushes its own manifest.** When the stored manifest still names the same config and the same layer digests and media types, push sends those bytes, so the manifest digest and the repo digest do not change.

## Consequences

- Disk use for images roughly halves. The index costs about one 512-byte header per file, a few percent of a typical layer.
- Resetting or losing `data.img` now loses images that were built, loaded or imported here, as in other engines that keep layers on a VM disk. Pulled images come back by pulling. Noodle has no flow that deletes `data.img` today; one added later must say this before it runs.
- Readers that used a local file now need the VM running. `docker save` and push wake it; that is already true for containers.
- The workload VM gets layers through the main VM, so a `--privileged` run on a cold Mac wakes both VMs.
- Exact reproduction depends on the unpacked tree not changing. Overlay lowerdirs are read-only to containers, so only a bug or manual edits inside the VM can break it, and the diff ID check catches that.

## Rejected

- **Pack again on demand.** New digests on every push and every save.
- **Keep both copies.** The current state; twice the disk for every image.
- **Delete only pulled layers.** Safe and simpler, but local builds, the images people care most about, stay double-stored.
