import Foundation

/// The trial copy of a Compose project: other names, free ports, empty volumes, and never the project's own files.
struct TryProject {
    typealias Spec = [String: Any]

    let name: String
    /// Written to the temporary Compose file.
    private(set) var model: Spec
    private(set) var builtImages: [String] = []
    /// What the trial leaves out, said before it starts and in the report.
    private(set) var notes: [String] = []
    /// Services that miss something they have in real life.
    private(set) var limited: Set<String> = []
    /// Everything reported on.
    private(set) var services: [String] = []

    /// The file Compose reads. Compose 5.5, which OrbStack ships, refuses the `\/` that Foundation writes for a slash.
    func composeFile() throws -> Data {
        try JSONSerialization.data(withJSONObject: model, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// `config` is `docker compose config --format json`, `folder` the project folder and `copy` its clone, nil without one.
    init(config: Spec, name: String, folder: String, copy: String?) {
        self.name = name
        model = config
        model["name"] = name
        var specs = (config["services"] as? [String: Spec] ?? [:]).filter { service, spec in
            // Nothing to start, so nothing to compare.
            let replicas = (spec["deploy"] as? Spec)?["replicas"] as? Int
            return (spec["scale"] as? Int ?? replicas ?? 1) > 0 && spec["provider"] == nil
        }
        services = specs.keys.sorted()
        var built: [String: String] = [:]
        for service in services where specs[service]?["build"] != nil {
            builtImages.append("\(name)-\(service)")
            if let image = specs[service]?["image"] as? String { built[Self.tagged(image)] = service }
        }
        let root = Self.realPath(folder)
        for service in services {
            guard var spec = specs[service] else { continue }
            image(&spec, service, built)
            separate(&spec, service)
            spec["volumes"] = (spec["volumes"] as? [Spec])?.compactMap { mount($0, of: service, root: root, copy: copy) }
            specs[service] = spec
        }
        model["services"] = specs
        // A volume with driver options can be a folder on the Mac, and an external one holds real data.
        model["volumes"] = (config["volumes"] as? Spec)?.mapValues { _ in Spec() }
        model["networks"] = (config["networks"] as? Spec)?.mapValues { network -> Spec in
            (network as? Spec ?? [:]).filter { !["name", "external"].contains($0.key) }
        }
    }

    /// A built image gets the trial's name, and everything that uses it follows. Tags and caches are not written.
    private func image(_ spec: inout Spec, _ service: String, _ built: [String: String]) {
        if var build = spec["build"] as? Spec {
            spec["image"] = "\(name)-\(service)"
            for key in ["tags", "cache_to"] { build[key] = nil }
            var contexts = build["additional_contexts"] as? Spec ?? [:]
            for base in Self.bases(build) { if let other = built[Self.tagged(base)], other != service { contexts[base] = "service:\(other)" } }
            if !contexts.isEmpty { build["additional_contexts"] = contexts }
            spec["build"] = build
        } else if let image = spec["image"] as? String, let other = built[Self.tagged(image)] {
            spec["image"] = "\(name)-\(other)"
        }
    }

    /// Takes away what would collide with the project itself or reach another container.
    private mutating func separate(_ spec: inout Spec, _ service: String) {
        // Others may use the container name as a host name, so it stays one inside the trial's networks.
        if let host = spec["container_name"] as? String, spec["network_mode"] == nil {
            spec["networks"] = (spec["networks"] as? Spec ?? ["default": Spec()]).mapValues { network -> Spec in
                var network = network as? Spec ?? [:]
                network["aliases"] = (network["aliases"] as? [String] ?? []) + [host]
                return network
            }
        }
        for key in ["container_name", "external_links", "profiles", "develop"] { spec[key] = nil }
        for key in ["network_mode", "pid", "ipc"] {
            guard let value = spec[key] as? String, value.hasPrefix("container:") else { continue }
            spec[key] = nil
            limit(service, "\(service) shares the \(key == "network_mode" ? "network" : key) of a container outside the project. The trial leaves that out.")
        }
        if let sources = spec["volumes_from"] as? [String] {
            spec["volumes_from"] = sources.filter { !$0.hasPrefix("container:") }
            if sources.contains(where: { $0.hasPrefix("container:") }) {
                limit(service, "\(service) uses the volumes of a container outside the project. The trial leaves them out.")
            }
        }
        // A service that exits until its database answers needs its restarts, and one that never recovers has to end.
        let policy = spec["restart"] as? String ?? (spec["deploy"] as? Spec).flatMap { ($0["restart_policy"] as? Spec)?["condition"] as? String }
        spec["restart"] = [nil, "no", "none"].contains(policy) ? "no" : "on-failure:8"
        if var deploy = spec["deploy"] as? Spec { deploy["restart_policy"] = nil; spec["deploy"] = deploy }
        spec["ports"] = (spec["ports"] as? [Spec])?.map { port in
            var port = port
            port["published"] = nil
            port["host_ip"] = "127.0.0.1"
            return port
        }
    }

    private mutating func limit(_ service: String, _ note: String) {
        limited.insert(service)
        notes.append(note)
    }

    private mutating func mount(_ mount: Spec, of service: String, root: String, copy: String?) -> Spec? {
        guard mount["type"] as? String == "bind", let written = mount["source"] as? String else { return mount }
        // Compose writes `$` as `$$`, and reads it the same way.
        let source = written.replacingOccurrences(of: "$$", with: "$")
        if source.hasSuffix("docker.sock") {
            limit(service, "\(service) uses the Docker socket. The trial leaves it out.")
            return nil
        }
        var mount = mount
        // The real place: a link in the clone would lead back to the person's own folder.
        let real = Self.realPath(source)
        let inside = real == root || real.hasPrefix(root + "/")
        if let copy, inside {
            mount["source"] = (copy + real.dropFirst(root.count)).replacingOccurrences(of: "$", with: "$$")
            return mount
        }
        guard FileManager.default.fileExists(atPath: real) else {
            limit(service, "\(service) uses \(source), which does not exist. The trial does not create it.")
            return nil
        }
        if mount["read_only"] as? Bool != true {
            mount["read_only"] = true
            limit(service, "\(service) can only read \(source) in the trial, \(inside ? "because this disk cannot make a quick copy of the project" : "because it is outside the project folder").")
        }
        return mount
    }

    /// Takes out services that cannot start, and those that cannot exist without them, so the rest still can.
    mutating func leaveOut(_ gone: [String: String]) -> [String: String] {
        guard var specs = model["services"] as? [String: Spec] else { return gone }
        var gone = gone
        while let next = specs.first(where: { gone[$0.key] == nil && Self.needs($0.value).contains { gone[$0] != nil } }) {
            let missing = Self.needs(next.value).filter { gone[$0] != nil }.sorted().joined(separator: ", ")
            gone[next.key] = "Needs \(missing), which did not start."
        }
        for service in gone.keys { specs[service] = nil }
        for (service, spec) in specs {
            specs[service]?["depends_on"] = (spec["depends_on"] as? Spec)?.filter { gone[$0.key] == nil }
            specs[service]?["links"] = (spec["links"] as? [String])?.filter { gone[Self.first($0)] == nil }
        }
        model["services"] = specs
        return gone
    }

    private static func first(_ text: String) -> String { String(text.prefix { $0 != ":" }) }

    /// Services this one shares a namespace, volumes or an image with.
    private static func needs(_ spec: Spec) -> Set<String> {
        var names = Set((spec["volumes_from"] as? [String] ?? []).map(first))
        let contexts = ((spec["build"] as? Spec)?["additional_contexts"] as? Spec ?? [:]).values.compactMap { $0 as? String }
        for value in ["network_mode", "pid", "ipc"].compactMap({ spec[$0] as? String }) + contexts where value.hasPrefix("service:") {
            names.insert(String(value.dropFirst(8)))
        }
        return names
    }

    /// `shop` and `shop:latest` are one image.
    static func tagged(_ image: String) -> String {
        image.contains("@") || image.split(separator: "/").last?.contains(":") == true ? image : image + ":latest"
    }

    /// The images a build starts from.
    private static func bases(_ build: Spec) -> [String] {
        let context = URL(fileURLWithPath: build["context"] as? String ?? "/")
        let file = context.appendingPathComponent(build["dockerfile"] as? String ?? "Dockerfile")
        let absolute = (build["dockerfile"] as? String).flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
        let text = build["dockerfile_inline"] as? String ?? (try? String(contentsOf: absolute ?? file, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ")
            guard words.first?.uppercased() == "FROM" else { return nil }
            return words.dropFirst().first { !$0.hasPrefix("--") }.map(String.init)
        }
    }

    /// With links resolved, also for something that does not exist yet.
    static func realPath(_ path: String) -> String {
        if let real = realpath(path, nil) { defer { free(real) }; return String(cString: real) }
        let url = URL(fileURLWithPath: path)
        return url.path == "/" ? "/" : (realPath(url.deletingLastPathComponent().path) as NSString).appendingPathComponent(url.lastPathComponent)
    }
}
