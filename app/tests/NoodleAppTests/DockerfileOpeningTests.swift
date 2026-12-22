import Foundation
import Testing
import UniformTypeIdentifiers
@testable import NoodleApp

@MainActor
final class FakePresenter: DockerfilePresenting {
    var presented: [URL] = []
    var relaunched: [[String]] = []
    func present(_ file: URL) { presented.append(file) }
    func relaunchFullApp(arguments: [String]) { relaunched.append(arguments) }
}

@MainActor
final class FakeDefaultApp: DefaultAppSetting {
    let thisApp = URL(fileURLWithPath: "/Applications/Noodle.app")
    var handlers: [String: URL] = [:]
    var fails = false
    var changes = 0
    func defaultApp(for type: UTType) -> URL? { handlers[type.identifier] }
    func setDefaultApp(_ app: URL, for type: UTType) async throws {
        if fails { throw CocoaError(.fileWriteNoPermission) }
        handlers[type.identifier] = app
        changes += 1
    }
}

@MainActor
@Suite struct DockerfileOpeningTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "dockerfile-open-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("FROM alpine:3.20\n".utf8).write(to: url.appending(path: "Dockerfile"))
        return url
    }

    @Test func fullAppShowsEachFileAndAFolderOpensItsDockerfile() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presenter = FakePresenter()
        DockerfileOpening.handle([dir, dir.appending(path: "missing")], menuBarOnly: false, presenter: presenter)
        #expect(presenter.presented.map(\.lastPathComponent) == ["Dockerfile"])
        #expect(presenter.relaunched.isEmpty)
    }

    @Test func menuBarCopyHandsFilesToTheFullApp() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presenter = FakePresenter()
        let file = dir.appending(path: "Dockerfile")
        DockerfileOpening.handle([file], menuBarOnly: true, presenter: presenter)
        #expect(presenter.presented.isEmpty)
        let arguments = try #require(presenter.relaunched.first)
        #expect(DockerfileOpening.files(fromArguments: ["--menubar-only"] + arguments).map(\.path) == [file.resolvingSymlinksInPath().path])
        // A relaunch back to the menu bar must not reopen the file.
        #expect(!Relaunch.arguments(from: ["Noodle"] + arguments, menuBarOnly: true).contains { $0.hasPrefix(DockerfileOpening.argumentPrefix) })
    }

    @Test func nothingToOpenDoesNothing() throws {
        let presenter = FakePresenter()
        let web = try #require(URL(string: "https://example.com/Dockerfile"))
        DockerfileOpening.handle([web], menuBarOnly: true, presenter: presenter)
        #expect(presenter.presented.isEmpty && presenter.relaunched.isEmpty)
    }

    @Test func buildTagComesFromTheFolderName() {
        #expect(DockerfileBuild.tag(for: URL(fileURLWithPath: "/src/My App_v2")) == "my-app-v2:dockerfile")
        #expect(DockerfileBuild.tag(for: URL(fileURLWithPath: "/src/my..app")) == "my-app:dockerfile")
        #expect(DockerfileBuild.tag(for: URL(fileURLWithPath: "/src/nginx")) == "nginx:dockerfile")
        #expect(DockerfileBuild.tag(for: URL(fileURLWithPath: "/src/---")) == "dockerfile-build:dockerfile")
    }

    // MARK: - Default app

    /// Fixed types: what macOS returns for the two extensions depends on whether a Noodle app is registered on this Mac.
    private func makeModel(_ fake: FakeDefaultApp, types: [UTType] = [.json, .xml]) throws -> DockerfileDefaultApp {
        let defaults = try #require(UserDefaults(suiteName: "dockerfile-default-\(UUID().uuidString)"))
        return DockerfileDefaultApp(setting: fake, defaults: defaults, lookUpTypes: { types })
    }

    @Test func makingNoodleTheDefaultRemembersThePreviousApp() async throws {
        let fake = FakeDefaultApp()
        let editor = URL(fileURLWithPath: "/Applications/Editor.app")
        let model = try makeModel(fake)
        for type in model.types { fake.handlers[type.identifier] = editor }
        model.refresh()
        #expect(model.current == editor && !model.isNoodle)
        await model.makeNoodleDefault()
        #expect(model.isNoodle && model.types.allSatisfy { model.previous[$0.identifier] == editor })
        #expect(model.types.allSatisfy { fake.handlers[$0.identifier] == fake.thisApp })
        await model.restorePrevious()
        #expect(model.current == editor && model.previous.isEmpty)
    }

    @Test func extensionsThatShareATypeChangeItOnce() async throws {
        let fake = FakeDefaultApp()
        let model = try makeModel(fake, types: [.json, .json])
        await model.makeNoodleDefault()
        #expect(model.types == [.json] && fake.changes == 1 && model.isNoodle)
    }

    @Test func nothingChangesUntilThePersonAsks() throws {
        let fake = FakeDefaultApp()
        let model = try makeModel(fake)
        model.refresh()
        #expect(fake.handlers.isEmpty && model.current == nil && model.previous.isEmpty)
    }

    @Test func aFailedChangeKeepsTheRecordAndSaysWhy() async throws {
        let fake = FakeDefaultApp()
        let editor = URL(fileURLWithPath: "/Applications/Editor.app")
        let model = try makeModel(fake)
        for type in model.types { fake.handlers[type.identifier] = editor }
        await model.makeNoodleDefault()
        fake.fails = true
        await model.restorePrevious()
        #expect(model.error != nil && model.previous.count == model.types.count && model.isNoodle)
    }

    @Test func eachTypeGetsBackItsOwnApp() async throws {
        let fake = FakeDefaultApp()
        let model = try makeModel(fake)
        let editor = URL(fileURLWithPath: "/Applications/Editor.app")
        let types = model.types
        try #require(types.count == 2)
        fake.handlers[types[0].identifier] = editor
        await model.makeNoodleDefault()
        await model.restorePrevious()
        #expect(fake.handlers[types[0].identifier] == editor)
        // The type that had no app keeps Noodle; nothing is invented for it.
        #expect(fake.handlers[types[1].identifier] == fake.thisApp)
    }
}
