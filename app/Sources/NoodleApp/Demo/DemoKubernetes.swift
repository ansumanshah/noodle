import Foundation
import NoodleCore

/// Demo actions stay in memory and never invoke the CLI or touch kubeconfig.
enum DemoKubernetes {
    static var initial: KubernetesSnapshot {
        let empty = DemoFlags.empty
        let down = DemoFlags.has("--demo-down")
        return KubernetesSnapshot(daemonRunning: !down, exists: !empty, running: !empty && !down,
                                  ready: !empty && !down, hasData: !empty, version: "k3s (demo)",
                                  apiPort: 6443, ports: Array(8080...8089) + [8443] + Array(30000...30009),
                                  kubeconfig: "~/.local/share/noodle/kubernetes/kubeconfig", hasKubeconfig: !empty,
                                  pods: empty || down ? [] : pods, podsError: "", argo: empty || down ? nil : apps)
    }

    static let apps = [
        ArgoApp(namespace: "argocd", name: "billing", sync: "OutOfSync", health: "Healthy", source: "github.com/example/deploy · billing", revision: "9b1c2f4"),
        ArgoApp(namespace: "argocd", name: "search", sync: "Synced", health: "Degraded", source: "github.com/example/deploy · search", revision: "41d07ae", problem: "Back-off pulling image \"registry.example/search:41d07ae\""),
        ArgoApp(namespace: "argocd", name: "web", sync: "Synced", health: "Healthy", source: "github.com/example/deploy · web", revision: "41d07ae"),
    ]

    static let pods = [
        KubernetesPod(namespace: "kube-system", name: "coredns-7c65d6cfc9-demo", phase: "Running", ready: "1/1", restarts: 0),
        KubernetesPod(namespace: "kube-system", name: "local-path-provisioner-demo", phase: "Running", ready: "1/1", restarts: 0),
        KubernetesPod(namespace: "default", name: "web-6d7f8b9c-demo", phase: "Running", ready: "1/1", restarts: 1),
    ]

    static func applying(_ action: KubernetesStore.Action, to snapshot: KubernetesSnapshot) -> KubernetesSnapshot {
        var next = snapshot
        switch action {
        case .start, .reset:
            next.exists = true; next.hasData = true; next.running = true; next.ready = true
            next.hasKubeconfig = true; next.pods = action == .reset ? Array(pods.prefix(2)) : pods
        case .stop:
            next.running = false; next.ready = false; next.pods = []; next.argo = nil
        case .remove:
            next.exists = false; next.hasData = false; next.running = false; next.ready = false
            next.hasKubeconfig = false; next.pods = []; next.argo = nil
        case .context: break
        }
        return next
    }
}
