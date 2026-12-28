import Foundation

/// An Argo CD application, as the cluster and Argo CD's own server both describe it.
public struct ArgoApp: Codable, Equatable, Identifiable, Sendable {
    public var namespace: String, name: String
    /// Whether the cluster runs what Git says: `Synced`, `OutOfSync` or `Unknown`.
    public var sync: String
    /// `Healthy`, `Progressing`, `Degraded`, `Suspended`, `Missing` or `Unknown`.
    public var health: String
    /// Where it comes from: the repository, then its folder or chart.
    public var source: String
    /// The start of the Git commit it runs, or a chart's version.
    public var revision: String
    public var isSyncing: Bool
    /// Why it is not well, in Argo CD's words.
    public var problem: String
    /// How the app itself wants to be deployed, such as `CreateNamespace=true`. A sync has to repeat them.
    public var options: [String]
    public var id: String { namespace + "/" + name }

    public init(namespace: String, name: String, sync: String, health: String, source: String = "", revision: String = "", isSyncing: Bool = false, problem: String = "", options: [String] = []) {
        self.namespace = namespace; self.name = name; self.sync = sync; self.health = health
        self.source = source; self.revision = revision; self.isSyncing = isSyncing; self.problem = problem; self.options = options
    }

    /// From `kubectl get applications.argoproj.io -o json`. Nil when that is not a list.
    public static func list(_ json: Data) -> [ArgoApp]? {
        guard let items = (try? JSONSerialization.jsonObject(with: json) as? [String: Any])?["items"] else { return nil }
        // Argo CD's own server says null when it has none.
        return (items as? [[String: Any]] ?? []).compactMap(ArgoApp.init).sorted { ($0.name, $0.namespace) < ($1.name, $1.namespace) }
    }

    init?(_ item: [String: Any]) {
        func part(_ from: [String: Any], _ key: String) -> [String: Any] { from[key] as? [String: Any] ?? [:] }
        let meta = part(item, "metadata"), spec = part(item, "spec"), status = part(item, "status")
        guard let name = meta["name"] as? String, let namespace = meta["namespace"] as? String else { return nil }
        // An application has one source, or a list of them.
        let source = (spec["source"] as? [String: Any]) ?? (spec["sources"] as? [[String: Any]])?.first ?? [:]
        let sync = part(status, "sync"), operation = part(status, "operationState"), health = part(status, "health")
        let phase = operation["phase"] as? String ?? ""
        let revision = sync["revision"] as? String ?? (sync["revisions"] as? [String])?.first ?? ""
        let condition = (status["conditions"] as? [[String: Any]])?.first { ($0["type"] as? String)?.hasSuffix("Error") == true }
        let failed = ["Failed", "Error"].contains(phase) ? operation["message"] as? String : nil
        let repository = (source["repoURL"] as? String ?? "").replacingOccurrences(of: #"^https?://([^@/]*@)?|\.git$"#, with: "", options: .regularExpression)
        self.init(namespace: namespace, name: name, sync: sync["status"] as? String ?? "Unknown", health: health["status"] as? String ?? "Unknown",
                  source: [repository, source["path"] as? String ?? source["chart"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
                  revision: revision.count == 40 && revision.allSatisfy(\.isHexDigit) ? String(revision.prefix(7)) : revision,
                  // An operation asked for and not yet picked up is in the object itself.
                  isSyncing: phase == "Running" || phase == "Terminating" || item["operation"] != nil,
                  problem: condition?["message"] as? String ?? failed ?? health["message"] as? String ?? "",
                  options: part(spec, "syncPolicy")["syncOptions"] as? [String] ?? [])
    }
}
