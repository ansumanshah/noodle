import Foundation

/// Compose records service dependencies as comma-separated name:condition:restart labels.
/// Operate on the project's existing containers without needing its original YAML on disk.
enum ComposeProject {
    enum OrderingError: LocalizedError {
        case cycle

        var errorDescription: String? { String(localized: "The Compose project has a dependency cycle. No containers were changed.") }
    }

    static func startOrder(_ containers: [ContainerSummary]) throws -> [ContainerSummary] {
        var remaining = containers.sorted {
            let serviceOrder = ($0.service ?? $0.name).localizedStandardCompare($1.service ?? $1.name)
            if serviceOrder != .orderedSame { return serviceOrder == .orderedAscending }
            let nameOrder = $0.name.localizedStandardCompare($1.name)
            return nameOrder == .orderedSame ? $0.id < $1.id : nameOrder == .orderedAscending
        }
        var ordered: [ContainerSummary] = []
        while !remaining.isEmpty {
            let services = Set(remaining.compactMap(\.service))
            guard let index = remaining.firstIndex(where: { container in
                services.isDisjoint(with: container.dependencies)
            }) else { throw OrderingError.cycle }
            ordered.append(remaining.remove(at: index))
        }
        return ordered
    }
}
