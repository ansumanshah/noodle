import Foundation
import NoodleCore

/// `noodle kubernetes argo`: what Argo CD deploys in the local cluster. It reads and patches Argo CD's own objects through
/// kubectl, so it needs no Argo CD address, login or command.
enum KubernetesArgo {
    /// Nil when Argo CD is not installed in the cluster.
    static func apps() throws -> [ArgoApp]? {
        let result = kubectl(["get", "applications.argoproj.io", "--all-namespaces", "-o", "json"])
        guard result.code == 0 else {
            if isMissing(result.out) { return nil }
            throw CLIError(result.out.isEmpty ? "Could not load Argo CD's applications." : result.out)
        }
        guard let apps = ArgoApp.list(Data(result.out.utf8)) else { throw CLIError("Could not read Argo CD's applications.") }
        return apps
    }

    static func isMissing(_ said: String) -> Bool { said.contains("the server doesn't have a resource type") || said.contains("could not find the requested resource") }

    /// Asks Argo CD to deploy what Git says now. What Git no longer has stays.
    static func sync(_ app: ArgoApp) throws {
        guard !app.isSyncing else { throw CLIError("\(app.name) is already syncing.") }
        let result = kubectl(["patch", "applications.argoproj.io", app.name, "--namespace", app.namespace, "--type", "merge", "--patch", try patch(app)])
        guard result.code == 0 else { throw CLIError(result.out.isEmpty ? "Could not sync \(app.name)." : result.out) }
    }
    static func patch(_ app: ArgoApp) throws -> String {
        var sync: [String: Any] = ["prune": false, "syncStrategy": ["hook": [String: String]()]]
        if !app.options.isEmpty { sync["syncOptions"] = app.options }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["operation": ["initiatedBy": ["username": "noodle"], "sync": sync]], options: .sortedKeys), as: UTF8.self)
    }

    /// By name, or `namespace/name` when two share one.
    static func find(_ name: String, in apps: [ArgoApp]) throws -> ArgoApp {
        let found = apps.filter { $0.name == name || $0.id == name }
        guard let app = found.first else {
            throw CLIError("Argo CD has no application named \(name)." + (apps.isEmpty ? "" : " It has: \(apps.map(\.name).joined(separator: ", ")).") )
        }
        guard found.count == 1 else { throw CLIError("Several applications are named \(name). Use one of: \(found.map(\.id).joined(separator: ", ")).") }
        return app
    }

    private static func kubectl(_ arguments: [String]) -> (code: Int32, out: String) {
        dk(["exec", K8s.container, "kubectl"] + arguments + ["--request-timeout=10s"], timeout: 20)
    }
}

func k8sArgo(_ args: [String]) {
    let usage = "usage: noodle kubernetes argo list [--json] | sync <app>"
    guard args.first == "list" && (args.count == 1 || args == ["list", "--json"]) || args.first == "sync" && args.count == 2 && !args[1].hasPrefix("-") else { usageDie(usage) }
    requireDaemon()
    guard inspectCluster().running else { die("Kubernetes is not running. Start it with `noodle kubernetes start`.", code: ExitCode.engineDown) }
    do {
        guard let apps = try KubernetesArgo.apps() else { die("Argo CD is not installed in this cluster.") }
        if args[0] == "sync" {
            let app = try KubernetesArgo.find(args[1], in: apps)
            try KubernetesArgo.sync(app)
            out("Argo CD is syncing \(app.name).")
        } else if args.contains("--json") {
            struct Document: Encodable { var schemaVersion = 1; let apps: [ArgoApp] }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            out(String(decoding: try encoder.encode(Document(apps: apps)), as: UTF8.self))
        } else {
            out(apps.isEmpty ? "Argo CD has no applications." : apps.map { app in
                [app.name, app.isSyncing ? "Syncing" : app.sync, app.health, app.revision, app.source].filter { !$0.isEmpty }.joined(separator: "  ")
            }.joined(separator: "\n"))
        }
    } catch { die(error) }
}
