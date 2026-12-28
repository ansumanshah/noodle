import Foundation
import NoodleCore

/// What the cluster has from this Mac, kept in the cluster's folder and deleted with it.
struct KubernetesImageRecord: Codable {
    struct Problem: Codable, Equatable {
        var image: String
        var text: String
    }
    /// The image each copied tag was, so a rebuild made while the cluster was off is copied at the next start.
    var copied: [String: String] = [:]
    var problems: [String: Problem] = [:]
    /// Older builds still in the cluster, removed once no container there uses them.
    var replaced: Set<String> = []

    var names: [String] { Set(copied.keys).union(problems.keys).sorted() }

    /// Notes the outcome for `tags`. After a problem the cluster still has the build it had before.
    mutating func finish(_ tags: [String], id: String, problem: String?) {
        for tag in tags {
            problems[tag] = problem.map { Problem(image: id, text: $0) }
            guard problem == nil else { continue }
            if let old = copied[tag], old != id { replaced.insert(old) }
            copied[tag] = id
        }
        replaced.subtract(copied.values)
    }

    mutating func forgetProblem(_ tag: String) {
        if problems.removeValue(forKey: tag) != nil { save() }
    }

    private static var file: URL { K8s.directory(paths).appendingPathComponent("images.json") }
    static func load() -> KubernetesImageRecord {
        (try? JSONDecoder().decode(KubernetesImageRecord.self, from: Data(contentsOf: file))) ?? KubernetesImageRecord()
    }
    func save() { if let data = try? JSONEncoder().encode(self) { try? data.write(to: Self.file, options: .atomic) } }
}
