import Foundation
import NoodleCore

extension ImageStore {
    // MARK: save / load (docker archive)

    /// The tar is written off the actor; the images' blobs stay pinned so a concurrent prune cannot delete them mid-write.
    /// The archive format has one image per tag, so a tag held for several platforms is saved for `platform`, else the Mac's own.
    public func save(_ names: [String], platform: Platform? = nil, to url: URL) async throws {
        let imgs = SaveOCILayout.named(try names.map { ($0, try resolve($0, platform: platform)) })
        let digests = imgs.flatMap { [$0.id] + $0.layers.map(\.digest) }
        pin(digests)
        defer { unpin(digests) }
        let vmTar = vmLayerTar
        try await Self.writeArchive(imgs, to: url, blobs: blobs, vmTar: vmTar)
    }

    /// A VM-only layer (ADR 0030) is written as its exact uncompressed tar from the VM, which is what Docker writes.
    @concurrent static func writeArchive(_ imgs: [LocalImage], to url: URL, blobs: BlobStore,
                                         vmTar: (@Sendable (LayerRef) async throws -> URL)? = nil) async throws {
        let w = try TarWriter(url: url)
        var written = Set<String>()
        var manifest: [[String: Any]] = []
        var repositories: [String: [String: String]] = [:]
        var layout = SaveOCILayout()
        var vmSizes: [String: Int64] = [:]   // VM tars already written, so a shared layer is fetched once
        for img in imgs {
            let cfgName = SaveOCILayout.blobPath(img.id)
            let cfgData = try blobs.read(img.id)
            if written.insert(cfgName).inserted { try w.addFile(cfgName, data: cfgData) }
            var layerPaths: [String] = []
            var layerBlobs: [(digest: String, size: Int64, mediaType: String)] = []
            for l in img.layers {
                if l.isVMOnly, !blobs.has(l.digest) {
                    // The VM gives back the uncompressed tar, whose digest is the diff ID.
                    let path = SaveOCILayout.blobPath(l.diffID)
                    if vmSizes[path] == nil {
                        guard let vmTar else { throw ImageError.io("layer \(Digest.short(l.digest)) is stored in the Noodle VM, which is not available") }
                        let tar = try await vmTar(l)
                        defer { try? FileManager.default.removeItem(at: tar) }
                        vmSizes[path] = (try FileManager.default.attributesOfItem(atPath: tar.path)[.size] as? NSNumber)?.int64Value ?? 0
                        written.insert(path)
                        try w.addFile(path, from: tar)
                    }
                    layerPaths.append(path); layerBlobs.append((l.diffID, vmSizes[path] ?? 0, MediaType.ociLayerTar))
                } else {
                    let path = SaveOCILayout.blobPath(l.digest)
                    if written.insert(path).inserted { try w.addFile(path, from: blobs.url(l.digest)) }
                    let size = (try FileManager.default.attributesOfItem(atPath: blobs.url(l.digest).path)[.size] as? NSNumber)?.int64Value ?? l.size
                    layerPaths.append(path); layerBlobs.append((l.digest, size, l.mediaType))
                }
            }
            try layout.add(img, configSize: cfgData.count, layers: layerBlobs, to: w, written: &written)
            manifest.append(["Config": cfgName, "RepoTags": img.repoTags, "Layers": layerPaths])
            for t in img.repoTags {
                let parts = t.split(separator: ":", maxSplits: 1).map(String.init)
                if parts.count == 2 { repositories[parts[0], default: [:]][parts[1]] = String(img.id.dropFirst(7)) }
            }
        }
        try layout.finish(w)
        try w.addFile("manifest.json", data: JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys, .withoutEscapingSlashes]))
        try w.addFile("repositories", data: JSONSerialization.data(withJSONObject: repositories, options: [.sortedKeys]))
        try w.finish()
    }

    /// Load a `docker save` archive (plain or gzip). Returns the loaded images.
    /// `reusableBlobs`: digests the caller already lets the builder read. A layer named `blobs/sha256/<hex>` for one
    /// of them, absent from the archive or present at the stored size, is not copied or hashed: the image uses the
    /// stored, verified blob instead.
    public func load(from url: URL, buildTags: [String]? = nil, expectedBuildConfigs: Set<String>? = nil, reusableBlobs: Set<String> = [],
                     platforms: [Platform] = [], maximumExpandedBytes: Int64 = .max, progress: @escaping ProgressHandler = { _ in }) async throws -> [LocalImage] {
        try validateCatalog()
        if let expectedBuildConfigs {
            guard !expectedBuildConfigs.isEmpty, buildTags != nil,
                  expectedBuildConfigs.allSatisfy({ $0.hasPrefix("sha256:") && Digest.isValid($0) }) else {
                throw ImageError.invalid("invalid builder config digest or tags")
            }
            guard !Gzip.isGzip(url) else { throw ImageError.invalid("builder archive must be uncompressed") }
        }
        // Gunzip, extraction, hashing and blob installs run off the actor; only the catalog change below runs on it.
        let items = try await readArchive(url, expectedImages: buildTags.map { _ in expectedBuildConfigs?.count ?? 1 }, expectedBuildConfigs: expectedBuildConfigs,
                                          reusableBlobs: reusableBlobs, maximumExpandedBytes: maximumExpandedBytes, progress: progress)
        let digests = items.flatMap { $0.layers.map(\.digest) }
        defer { unpin(digests) }
        var images = images
        var loaded: [LocalImage] = []
        func has(_ item: ArchiveImage, _ wanted: Platform) -> Bool {
            wanted.matches(os: item.config.os ?? "linux", architecture: item.config.architecture ?? "arm64", variant: item.config.variant)
        }
        for wanted in platforms where !items.contains(where: { has($0, wanted) }) { throw ImageError.invalid("the archive has no image for \(wanted)") }
        for item in items where platforms.isEmpty || platforms.contains(where: { has(item, $0) }) {
            let cfg = item.config
            let id = try blobs.put(item.configData)
            var img = images[id] ?? LocalImage(
                id: id, manifestDigest: nil, repoTags: [], repoDigests: [], config: cfg, layers: fillingUnpacked(item.layers),
                created: ISO8601.parse(cfg.created) ?? Date(), os: cfg.os ?? "linux", architecture: cfg.architecture ?? "arm64",
                variant: cfg.variant, parent: "", comment: "")
            for t in buildTags ?? item.repoTags {
                do {
                    // One archive may carry a tag for several platforms.
                    Self.setTag(&images, familiar: try ImageReference.parse(t).familiar, on: &img, sharing: Set(loaded.map(\.id)))
                } catch { throw ImageError.invalid("invalid RepoTag \(t)") }
            }
            images[id] = img
            loaded.append(img)
        }
        try persist(images)
        return loaded
    }

    struct ArchiveImage: Sendable {
        let configData: Data
        let config: ImageConfig
        let layers: [LayerRef]
        let repoTags: [String]
    }

    /// Extracts and installs the archive's layers. Each layer is pinned before install; the caller unpins on success.
    @concurrent nonisolated func readArchive(_ url: URL, expectedImages: Int?, expectedBuildConfigs: Set<String>?, reusableBlobs: Set<String> = [],
                                             maximumExpandedBytes: Int64, progress: @escaping ProgressHandler) async throws -> [ArchiveImage] {
        var pinned: [String] = []
        do {
            let options = ArchiveOptions(expectedImages: expectedImages, expectedBuildConfigs: expectedBuildConfigs, reusableBlobs: reusableBlobs,
                                         maximumExpandedBytes: maximumExpandedBytes)
            return try await readArchive(url, options: options, progress: progress, pinned: &pinned)
        } catch {
            await unpin(pinned)
            throw error
        }
    }

    private struct ArchiveOptions {
        let expectedImages: Int?
        let expectedBuildConfigs: Set<String>?
        let reusableBlobs: Set<String>
        let maximumExpandedBytes: Int64
    }

    /// The archive's regular files by name, its links, and the layers it left out because the store already holds them.
    private struct ArchiveContents {
        var files: [String: URL] = [:]
        var links: [String: String] = [:]
        var reused: [String: String] = [:]

        func file(_ name: String) -> URL? {
            if let f = files[name] { return f }
            if var l = links[name] {
                if !l.contains("/") || files[l] == nil, let dir = name.split(separator: "/").dropLast().first, files[l] == nil {
                    l = String(dir).isEmpty ? l : (String(dir) + "/" + l)
                    if let f = files[l] { return f }
                }
                return files[l]
            }
            return nil
        }
    }

    @concurrent nonisolated private func readArchive(_ url: URL, options: ArchiveOptions, progress: @escaping ProgressHandler,
                                                     pinned: inout [String]) async throws -> [ArchiveImage] {
        var source = url
        var cleanup: [URL] = []
        defer { for c in cleanup { try? FileManager.default.removeItem(at: c) } }
        if Gzip.isGzip(url) {
            let plain = blobs.tempURL()
            cleanup.append(plain)
            _ = try Gzip.decompress(url, to: plain, maximumSize: options.maximumExpandedBytes)
            source = plain
        }
        let reader = try TarReader(url: source)
        let workDir = paths.tmpDir.appendingPathComponent("load-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        cleanup.append(workDir)

        let contents = try unpack(reader, into: workDir, reusableBlobs: options.reusableBlobs)
        guard let mf = contents.file("manifest.json"),
              let items = try JSONSerialization.jsonObject(with: BlobStore.readMetadata(mf)) as? [[String: Any]] else {
            throw ImageError.invalid("archive has no manifest.json (only docker save format is supported)")
        }
        if let n = options.expectedImages, items.count != n { throw ImageError.invalid("builder must produce exactly \(n) image\(n == 1 ? "" : "s")") }
        var out: [ArchiveImage] = []
        for item in items {
            out.append(try await archiveImage(item, contents, options, progress: progress, pinned: &pinned))
        }
        return out
    }

    nonisolated private func unpack(_ reader: TarReader, into workDir: URL, reusableBlobs: Set<String>) throws -> ArchiveContents {
        var contents = ArchiveContents()
        var n = 0
        while let e = try reader.next() {
            let name = e.name.hasPrefix("./") ? String(e.name.dropFirst(2)) : e.name
            if e.isFile, name.hasPrefix("blobs/sha256/") {
                let digest = "sha256:" + name.dropFirst("blobs/sha256/".count)
                if reusableBlobs.contains(digest), blobs.has(digest),
                   (try? FileManager.default.attributesOfItem(atPath: blobs.url(digest).path)[.size] as? NSNumber)?.int64Value == e.size {
                    contents.reused[name] = digest
                    continue
                }
            }
            if e.isFile {
                n += 1
                let dest = workDir.appendingPathComponent("f\(n)")
                try reader.copy(e, to: dest)
                contents.files[name] = dest
            } else if e.type == UInt8(ascii: "2") || e.type == UInt8(ascii: "1") {
                contents.links[name] = e.linkName.hasPrefix("./") ? String(e.linkName.dropFirst(2)) : e.linkName
            }
        }
        return contents
    }

    /// One `manifest.json` entry: checks its config against the layer list, then pins and installs each layer.
    @concurrent nonisolated private func archiveImage(_ item: [String: Any], _ contents: ArchiveContents, _ options: ArchiveOptions,
                                                      progress: @escaping ProgressHandler, pinned: inout [String]) async throws -> ArchiveImage {
        guard let cfgName = item["Config"] as? String, let cfgFile = contents.file(cfgName),
              let layerNames = item["Layers"] as? [String] else { throw ImageError.invalid("bad manifest.json entry") }
        let cfgData = try BlobStore.readMetadata(cfgFile)
        if let expected = options.expectedBuildConfigs {
            let actual = Digest.sha256(cfgData)
            guard expected.contains(actual) else { throw ImageError.digestMismatch(expected: expected.sorted().joined(separator: ", "), actual: actual) }
        }
        let cfg = try JSONDecoder().decode(ImageConfig.self, from: cfgData)
        let diffIDs = cfg.rootfs?.diffIDs ?? []
        guard diffIDs.count == layerNames.count else { throw ImageError.invalid("layer count does not match config") }
        guard diffIDs.allSatisfy(Digest.isValid) else { throw ImageError.invalid("bad diff id in image config") }
        var refs: [LayerRef] = []
        for (i, ln) in layerNames.enumerated() {
            refs.append(try await installLayer(ln, diffID: diffIDs[i], contents, options, pinned: &pinned))
            progress(ProgressEvent(id: Digest.short(refs[i].digest), status: "Loading layer"))
        }
        return ArchiveImage(configData: cfgData, config: cfg, layers: refs, repoTags: (item["RepoTags"] as? [String]) ?? [])
    }

    @concurrent nonisolated private func installLayer(_ ln: String, diffID: String, _ contents: ArchiveContents, _ options: ArchiveOptions,
                                                      pinned: inout [String]) async throws -> LayerRef {
        let lf: URL, digest: String
        // The native builder names a base layer it did not send; it is one the store holds.
        let named = ln.hasPrefix("blobs/sha256/") ? "sha256:" + ln.dropFirst("blobs/sha256/".count) : nil
        let known = contents.reused[ln] ?? named.flatMap { contents.file(ln) == nil && options.reusableBlobs.contains($0) ? $0 : nil }
        if let known {
            lf = blobs.url(known); digest = known
        } else {
            guard let f = contents.file(ln) else { throw ImageError.invalid("missing layer \(ln)") }
            lf = f; digest = try Digest.sha256(file: f)
        }
        await pin([digest]); pinned.append(digest)
        if known != nil, !blobs.has(digest) { try await restoreVMOnly(digest) }   // a base layer only the VM holds
        if known != nil, !blobs.has(digest) { throw ImageError.invalid("missing layer \(ln)") }
        let gz = Gzip.isGzip(lf)
        let size = (try FileManager.default.attributesOfItem(atPath: lf.path)[.size] as? NSNumber)?.int64Value ?? 0
        if !blobs.has(digest) {
            let keep = blobs.tempURL()
            try FileManager.default.copyItem(at: lf, to: keep)
            try blobs.install(keep, as: digest)
        }
        return LayerRef(digest: digest, diffID: diffID, mediaType: gz ? MediaType.dockerLayerGzip : MediaType.ociLayerTar, size: size)
    }
}
