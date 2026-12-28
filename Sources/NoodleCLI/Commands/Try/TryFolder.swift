import Darwin
import Foundation
import NoodleCore

/// The folder of one trial. It exists as long as anything of the trial does, so a later run can finish the cleanup.
struct TryFolder {
    static var root: URL { paths.root.appendingPathComponent("try", isDirectory: true) }

    let url: URL
    var name: String { url.lastPathComponent }
    var compose: URL { url.appendingPathComponent("compose.json") }
    var config: URL { url.appendingPathComponent("config.json") }
    /// Says where the clone of the project is, when it is not in here.
    private var elsewhere: URL { url.appendingPathComponent("clone") }

    /// The folder that Compose takes a project from: that of the first file, or the nearest one up with a Compose file.
    static func projectFolder(from folder: String, files: [String],
                              environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        func parent(_ path: String) -> String { URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: folder, isDirectory: true)).deletingLastPathComponent().path }
        if let file = files.first { return parent(file) }
        let dotEnv = (try? String(contentsOfFile: folder + "/.env", encoding: .utf8)) ?? ""
        func setting(_ key: String) -> String? {
            environment[key] ?? dotEnv.split(separator: "\n").last { $0.hasPrefix(key + "=") }
                .map { $0.dropFirst(key.count + 1).trimmingCharacters(in: CharacterSet(charactersIn: " \"'\r")) }
        }
        if let list = setting("COMPOSE_FILE"), let file = list.components(separatedBy: setting("COMPOSE_PATH_SEPARATOR") ?? ":").first, !file.isEmpty {
            return parent(file)
        }
        var at = URL(fileURLWithPath: folder, isDirectory: true)
        while at.path != "/" {
            for name in ["compose.yaml", "compose.yml", "docker-compose.yml", "docker-compose.yaml"]
            where FileManager.default.fileExists(atPath: at.appendingPathComponent(name).path) { return at.path }
            at.deleteLastPathComponent()
        }
        return folder
    }

    /// An instant clone that takes no space, on the disk the project is on. nil when that disk cannot clone.
    func clone(_ project: String) -> String? {
        let source = TryProject.realPath(project)
        let near = url.appendingPathComponent("project").path
        if clonefile(source, near, 0) == 0 { return near }
        guard errno == EXDEV, let other = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                                        appropriateFor: URL(fileURLWithPath: source), create: true) else { return nil }
        try? Data(other.path.utf8).write(to: elsewhere)
        let far = other.appendingPathComponent("project").path
        return clonefile(source, far, 0) == 0 ? far : nil
    }

    /// Removes every container, network, volume and image of the trial, by label, so a broken Compose file cannot stop it.
    /// True when nothing is left; otherwise the folder stays for the next run.
    func removeEverything() -> Bool {
        let engine = EngineEndpoint(name: "noodle", socketPath: socketPath)
        let filter = urlEscape(#"{"label":["com.docker.compose.project=\#(name)"]}"#)
        func names(_ path: String, _ key: String, in list: String? = nil) throws -> [String] {
            let value = try engine.object("GET", path).value
            return ((list.map { (value as? JSON)?[$0] } ?? value) as? [JSON] ?? []).compactMap { $0[key] as? String }
        }
        do {
            // Again until nothing shows up: a Compose that was just stopped may have had one more on its way.
            for round in 0..<10 {
                if round > 0 { Thread.sleep(forTimeInterval: 0.3) }
                let containers = try names("/containers/json?all=1&filters=\(filter)", "Id")
                for id in containers { try engine.call("DELETE", "/containers/\(id)?force=1&v=1", ok: [404, 409]) }
                let networks = try names("/networks?filters=\(filter)", "Id")
                for id in networks { try engine.call("DELETE", "/networks/\(id)", ok: [403, 404, 409]) }
                let volumes = try names("/volumes?filters=\(filter)", "Name", in: "Volumes")
                for id in volumes { try engine.call("DELETE", "/volumes/\(urlEscape(id))?force=1", ok: [404, 409]) }
                guard containers.isEmpty, networks.isEmpty, volumes.isEmpty else { continue }
                for service in builtServices { _ = try? engine.call("DELETE", "/images/\(urlEscape("\(name)-\(service)"))?force=1", ok: [404, 409]) }
                if let far = try? String(contentsOf: elsewhere, encoding: .utf8) { try? FileManager.default.removeItem(atPath: far) }
                try FileManager.default.removeItem(at: url)
                return true
            }
        } catch {}
        return false
    }

    private var builtServices: [String] {
        // The project as it was read: a service that was left out later may have been built already.
        let model = (try? Data(contentsOf: config)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSON }
        return (model?["services"] as? [String: JSON] ?? [:]).filter { $0.value["build"] != nil }.map(\.key)
    }

    /// Locked while its trial runs. nil when another process has it.
    func lock() -> Int32? {
        let fd = open(url.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
        close(fd)
        return nil
    }

    /// A trial that was killed leaves its folder, unlocked. Its containers go before the folder does.
    static func removeLeftovers() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix("noodle-try-") {
            let folder = TryFolder(url: root.appendingPathComponent(name, isDirectory: true))
            guard let lock = folder.lock() else { continue }
            _ = folder.removeEverything()
            close(lock)
        }
    }
}
