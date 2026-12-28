import Foundation
import NoodleCore

extension ImageStore {
    /// Uploads one layer (or finds the registry already has it) and returns the descriptor the manifest refers to it by.
    func pushLayer(_ layer: LayerRef, to ref: ImageReference, credential: RegistryCredential?,
                   progress: @escaping ProgressHandler) async throws -> Descriptor {
        let short = Digest.short(layer.digest)
        // A layer only the VM holds (ADR 0030): the registry may already have it, or another repository on it may.
        // Only when neither does is the blob made again: downloaded, or for a plain tar taken from the VM.
        pin([layer.digest])
        defer { unpin([layer.digest]) }
        var vmTar: URL?
        if layer.isVMOnly, !blobs.has(layer.digest) {
            if layer.guestMedia != "tar" {
                let desc = Descriptor(mediaType: layer.mediaType == MediaType.ociLayerTar ? MediaType.dockerLayerGzip : layer.mediaType,
                                      digest: layer.digest, size: layer.size)
                if try await registry.blobExists(ref, digest: layer.digest, credential: credential) {
                    progress(ProgressEvent(id: short, status: "Layer already exists"))
                    return desc
                }
                var mounted: String?
                for from in sources(layer).compactMap({ Self.sameRegistryPath($0, as: ref) }) {
                    guard (try? await registry.mountBlob(ref, digest: layer.digest, from: from, credential: credential)) == true else { continue }
                    mounted = from
                    break
                }
                if let mounted {
                    progress(ProgressEvent(id: short, status: "Mounted from \(mounted)"))
                    return desc
                }
            }
            do { try await restoreBlob(layer) } catch where layer.guestMedia != "tar" {
                // No registry still has it: compress the VM's exact tar, which gets a new compressed digest.
                vmTar = try await vmTarFile(layer)
            }
        }
        defer { if let vmTar { try? FileManager.default.removeItem(at: vmTar) } }
        var digest = layer.digest, size = layer.size, media = layer.mediaType
        var uploadFile = vmTar ?? blobs.url(layer.digest)
        var tmp: URL?
        if layer.guestMedia == "tar" || vmTar != nil {
            let gz = blobs.tempURL()
            let r = try Gzip.compress(uploadFile, to: gz)
            digest = r.outputDigest; size = r.outputSize; media = MediaType.dockerLayerGzip
            uploadFile = gz; tmp = gz
        } else if media == MediaType.ociLayerZstd {
            media = MediaType.ociLayerZstd
        }
        defer { if let tmp { try? FileManager.default.removeItem(at: tmp) } }
        if try await registry.blobExists(ref, digest: digest, credential: credential) {
            progress(ProgressEvent(id: short, status: "Layer already exists"))
        } else {
            progress(ProgressEvent(id: short, status: "Preparing"))
            let throttle = Throttle()
            try await registry.pushBlob(ref, digest: digest, file: uploadFile, credential: credential) { done, total in
                if throttle.allow() { progress(ProgressEvent(id: short, status: "Pushing", current: done, total: total)) }
            }
            progress(ProgressEvent(id: short, status: "Pushed"))
        }
        return Descriptor(mediaType: media == MediaType.ociLayerTar ? MediaType.dockerLayerGzip : media, digest: digest, size: size)
    }
}
