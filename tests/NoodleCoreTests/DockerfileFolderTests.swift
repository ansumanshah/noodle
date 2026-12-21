import Foundation
import Testing
@testable import NoodleCore

/// Reading only regular files within the size cap, and writing fixes onto the real file without losing its settings.
@Suite struct DockerfileFolderTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "dockerfile-folder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func readsAFolderAndItsDockerignore() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("FROM alpine:3.20\n".utf8).write(to: dir.appending(path: "Containerfile"))
        var read = try DockerfileFolder.read(dir)
        #expect(read.file.lastPathComponent == "Containerfile" && read.dockerignore == nil)
        try Data(".git\n".utf8).write(to: dir.appending(path: "Containerfile.dockerignore"))
        read = try DockerfileFolder.read(dir)
        #expect(read.dockerignore == ".git\n" && read.dockerignoreURL.lastPathComponent == "Containerfile.dockerignore")
        #expect(throws: DockerfileFolder.FileError.self) { try DockerfileFolder.read(dir.appending(path: "missing")) }
    }

    @Test func devicesAndOversizedFilesAreRefusedQuickly() throws {
        #expect(DockerfileFolder.resolve(URL(fileURLWithPath: "/dev/zero")) == nil)
        #expect(throws: DockerfileFolder.FileError.self) { try DockerfileFolder.read(URL(fileURLWithPath: "/dev/zero")) }
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let big = dir.appending(path: "Dockerfile")
        try Data(count: DockerfileFolder.sizeLimit + 1).write(to: big)
        #expect(throws: DockerfileFolder.FileError.tooLarge(big.resolvingSymlinksInPath().path)) { try DockerfileFolder.read(big) }
    }

    @Test func anUnreadableDockerignoreIsNotReportedAsMissing() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("FROM alpine:3.20\nUSER 1\n".utf8).write(to: dir.appending(path: "Dockerfile"))
        try FileManager.default.createDirectory(at: dir.appending(path: ".dockerignore"), withIntermediateDirectories: false)
        let read = try DockerfileFolder.read(dir)
        #expect(read.dockerignoreUnreadable)
        #expect(!read.findings.contains { $0.rule == .dockerignore })
    }

    @Test func symlinkedFilesResolveAndTheRealFileIsWritten() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appending(path: "real.dockerfile")
        try Data("FROM alpine:3.20\n".utf8).write(to: real)
        let link = dir.appending(path: "Dockerfile")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let read = try DockerfileFolder.read(link)
        #expect(read.file.lastPathComponent == "real.dockerfile")
        try DockerfileFolder.write("FROM alpine:3.21\n", to: link)
        #expect(try String(contentsOf: real, encoding: .utf8) == "FROM alpine:3.21\n")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
    }

    @Test func aLinkPointingOutsideTheFolderIsNotWritten() throws {
        let dir = try folder(), outside = try folder()
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: outside) }
        let target = outside.appending(path: "secret")
        try Data("x\n".utf8).write(to: target)
        let link = dir.appending(path: ".dockerignore")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: DockerfileFolder.FileError.self) { try DockerfileFolder.write("y\n", to: link, within: dir) }
        #expect(try String(contentsOf: target, encoding: .utf8) == "x\n")
    }

    @Test func writingKeepsPermissionsAndRefusesReadOnlyFiles() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "Dockerfile")
        try Data("FROM alpine:3.20\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        try DockerfileFolder.write("FROM alpine:3.21\n", to: file)
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(permissions == 0o640)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        #expect(throws: DockerfileFolder.FileError.readOnly(file.resolvingSymlinksInPath().path)) {
            try DockerfileFolder.write("FROM alpine:3.22\n", to: file)
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "FROM alpine:3.21\n")
    }

    @Test func aMissingDockerignoreIsCreated() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ignore = dir.appending(path: ".dockerignore")
        try DockerfileFolder.write(".git\n", to: ignore)
        #expect(try String(contentsOf: ignore, encoding: .utf8) == ".git\n")
    }
}
