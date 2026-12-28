import Foundation
import NoodleCore
import NoodleModels

extension ModelStore {
    private var huggingFaceDirectory: URL { weights.appendingPathComponent("huggingface", isDirectory: true) }

    func huggingFacePath(for reference: LocalModelHuggingFace.Reference) -> URL {
        huggingFaceDirectory.appendingPathComponent(reference.storageKey, isDirectory: true)
            .appendingPathComponent("model.gguf")
    }

    func huggingFaceReceipt(at bundle: URL, for reference: LocalModelHuggingFace.Reference? = nil) throws -> LocalModelHuggingFace.Receipt {
        let receiptFile = bundle.appendingPathComponent("receipt.json")
        let directoryInfo = try bundle.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let receiptInfo = try receiptFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard directoryInfo.isDirectory == true, directoryInfo.isSymbolicLink != true,
              receiptInfo.isRegularFile == true, receiptInfo.isSymbolicLink != true,
              let receiptSize = receiptInfo.fileSize, (1...65_536).contains(receiptSize) else {
            throw CLIError("invalid Hugging Face model installation")
        }
        let receipt = try JSONDecoder().decode(LocalModelHuggingFace.Receipt.self, from: Data(contentsOf: receiptFile))
        let storedReference = try LocalModelHuggingFace.Reference(receipt.logicalID)
        guard bundle.lastPathComponent == storedReference.storageKey,
              reference == nil || reference == storedReference else {
            throw CLIError("Hugging Face weights and receipt do not match; remove this installation before pulling again")
        }
        for (name, file) in zip(receipt.storedNames, receipt.files) {
            let info = try bundle.appendingPathComponent(name).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw CLIError("invalid Hugging Face model installation") }
            guard let size = info.fileSize, size >= 0, UInt64(size) == file.bytes else {
                throw CLIError("Hugging Face weights and receipt do not match; remove this installation before pulling again")
            }
        }
        return receipt
    }

    func huggingFaceModels() -> [LocalModel] {
        let bundles = (try? FileManager.default.contentsOfDirectory(at: huggingFaceDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
        return bundles.compactMap { bundle in
            guard let receipt = try? huggingFaceReceipt(at: bundle) else { return nil }
            let pin = ModelCatalog.entries[receipt.logicalID]
            let name = pin?.name ?? LocalModel.displayName(forID: receipt.logicalID)
            return LocalModel(id: receipt.logicalID, name: name, bytes: receipt.totalBytes,
                              installed: true, downloadable: true, residentBytes: pin?.residentBytes)
        }
    }

    func pullHuggingFace(_ reference: LocalModelHuggingFace.Reference,
                         report: (@Sendable (LocalModelPullProgress) -> Void)?) throws {
        let target = huggingFacePath(for: reference)
        // Re-pulls verify the installed immutable receipt, without following a moving Hub branch.
        if FileManager.default.fileExists(atPath: target.deletingLastPathComponent().path) {
            let receipt = try huggingFaceReceipt(at: target.deletingLastPathComponent(), for: reference)
            if receipt.projector == nil, try ModelCatalog.huggingFaceReceipt(reference.id)?.projector != nil {
                throw CLIError("the installed \(reference.id) is from before Noodle could talk to it. Remove it, then pull it again to add its voice.")
            }
            report?(.init(phase: .verifying, receivedBytes: receipt.totalBytes, totalBytes: receipt.totalBytes))
            for (name, file) in zip(receipt.storedNames, receipt.files) {
                let stored = target.deletingLastPathComponent().appendingPathComponent(name)
                guard try Digest.sha256(file: stored) == file.sha256 else {
                    throw CLIError("installed Hugging Face weights differ from their receipt. Remove \(reference.id) before pulling again.")
                }
                try checkGGUF(stored)
            }
            report?(.init(phase: .installed, receivedBytes: receipt.totalBytes, totalBytes: receipt.totalBytes))
            return
        }

        let receipt = try ModelCatalog.huggingFaceReceipt(reference.id) ?? resolveHuggingFace(reference)
        let total = receipt.totalBytes
        try requireBudget(LocalModel(id: reference.id, name: reference.id, bytes: total, installed: false, downloadable: true,
                                     residentBytes: ModelCatalog.entries[reference.id]?.residentBytes), containerBytes: 0)
        err("Downloading \(reference.id) · \(receipt.filename) (\(total) bytes\(receipt.shards.map { ", \($0.count) shards" } ?? ""))")
        if let pin = ModelCatalog.entries[reference.id] { printLicense(pin.terms) } else {
            err("License: see https://huggingface.co/\(reference.organization)/\(reference.repository)")
        }
        try stage { staging in
            var done: UInt64 = 0
            for (name, file) in zip(receipt.storedNames, receipt.files) {
                let downloaded = staging.appendingPathComponent(name)
                let offset = done
                try download(receipt.downloadURL(file.filename).absoluteString, to: downloaded, sha256: file.sha256,
                             totalBytes: file.bytes, report: report.map { report in
                    { @Sendable p in report(.init(phase: p.phase, receivedBytes: offset + p.receivedBytes, totalBytes: total)) }
                })
                let size = try downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize
                guard size.map({ $0 >= 0 && UInt64($0) == file.bytes }) == true else {
                    throw CLIError("download size differs from Hugging Face metadata")
                }
                done += file.bytes
            }
            try install(staging.appendingPathComponent(receipt.storedNames[0]), at: target, receipt: receipt)
        }
        report?(.init(phase: .installed, receivedBytes: total, totalBytes: total))
    }

    private func resolveHuggingFace(_ reference: LocalModelHuggingFace.Reference) throws -> LocalModelHuggingFace.Receipt {
        let result = try withHuggingFaceAuth(for: reference.metadataURL.absoluteString) { auth in
            run("/usr/bin/curl", auth + [
                "--disable", "--fail", "--silent", "--show-error", "--location",
                "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "20",
                "--max-time", "60", "--max-filesize", "8388608", reference.metadataURL.absoluteString,
            ], extraEnv: curlProxyEnvironment)
        }
        guard result.code == 0 else {
            throw CLIError("could not fetch Hugging Face model metadata. \(result.out)")
        }
        return try LocalModelHuggingFace.resolve(Data(result.out.utf8), for: reference)
    }
}
