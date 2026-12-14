import Foundation

/// A project's services and what waits for what, read from the containers' Compose labels.
struct ComposeGraph: Equatable {
    struct Service: Identifiable, Equatable {
        var name: String
        var containers: [ContainerSummary]
        /// Services in this project that start before this one.
        var dependencies: [String]
        var id: String { name }
        var runningCount: Int { containers.filter(\.isRunning).count }
        var failed: Bool { containers.contains(where: \.hasFailed) }
        var image: String { containers.first?.image ?? "" }
        var networks: [String] { Set(containers.flatMap(\.networks)).sorted() }
        var publishedPorts: [PortMapping] {
            var seen = Set<Int>()
            return containers.flatMap(\.publishedPorts).filter { seen.insert($0.publicPort ?? 0).inserted }
                .sorted { ($0.publicPort ?? 0) < ($1.publicPort ?? 0) }
        }
    }

    struct Edge: Hashable { var from: String; var to: String }

    /// Columns from left to right: a service sits one past the deepest service it waits for.
    var columns: [[Service]]
    var edges: [Edge]

    init(_ containers: [ContainerSummary]) {
        let members = Dictionary(grouping: containers) { $0.service ?? $0.name }
        let services = members.map { name, list in
            Service(name: name, containers: list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                    dependencies: Set(list.flatMap(\.dependencies)).filter { $0 != name && members[$0] != nil }.sorted())
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let byName = Dictionary(uniqueKeysWithValues: services.map { ($0.name, $0) })
        var depth: [String: Int] = [:]
        // `path` breaks a dependency cycle: the edge back into it adds no depth.
        func place(_ name: String, path: Set<String>) -> Int {
            if let known = depth[name] { return known }
            let below = (byName[name]?.dependencies ?? []).filter { !path.contains($0) }
                .map { place($0, path: path.union([name])) + 1 }.max() ?? 0
            depth[name] = below
            return below
        }
        for service in services { _ = place(service.name, path: []) }
        columns = (0...(depth.values.max() ?? 0)).map { level in services.filter { depth[$0.name] == level } }
            .filter { !$0.isEmpty }
        edges = services.flatMap { s in s.dependencies.map { Edge(from: $0, to: s.name) } }
    }

    /// Compose prefixes its networks with the project name; the graph only needs the rest.
    static func shortNetwork(_ name: String, project: String) -> String {
        name.hasPrefix(project + "_") ? String(name.dropFirst(project.count + 1)) : name
    }
}
