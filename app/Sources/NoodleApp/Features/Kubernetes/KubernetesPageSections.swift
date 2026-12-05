import SwiftUI

struct KubernetesPorts: View {
    let snapshot: KubernetesSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ports").font(.headline)
            Text(verbatim: "API server: https://127.0.0.1:\(snapshot.apiPort)")
                .font(.callout.monospaced()).textSelection(.enabled)
            Text("LoadBalancer and NodePort services are forwarded to this Mac on these ports\(snapshot.running ? ":" : " when the cluster runs:")")
                .font(.callout).foregroundStyle(.secondary)
            if snapshot.ports.isEmpty {
                Text("No service ports forwarded.").foregroundStyle(.secondary)
            } else {
                Text(verbatim: Self.summary(snapshot.ports)).font(.callout.monospaced()).textSelection(.enabled)
            }
        }
    }

    /// The first few ports, then how many more: "3000, 3001, 4000 and 18 more".
    static func summary(_ ports: [Int], shown: Int = 4) -> String {
        let head = ports.prefix(shown).map(String.init).joined(separator: ", ")
        let rest = ports.count - shown
        return rest > 0 ? head + String(localized: " and \(rest) more") : head
    }
}

struct KubernetesPods: View {
    let pods: [KubernetesPod]
    let error: String
    let running: Bool
    /// True when the cluster has pods, so an empty list means the search hid them all.
    var filtered = false
    @Binding var selection: KubernetesPod.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pods · All namespaces").font(.headline)
            if !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Status.warning).textSelection(.enabled)
            } else if pods.isEmpty && filtered {
                Text("No pods match.").foregroundStyle(.secondary)
            } else if pods.isEmpty {
                Text(running ? "No pods in this cluster." : "Start Kubernetes to see pods.").foregroundStyle(.secondary)
            } else {
                Table(pods, selection: $selection) {
                    // Name takes whatever the fixed columns leave, so every column fits the card.
                    TableColumn("Name", value: \.name).width(min: 160)
                    TableColumn("Namespace", value: \.namespace).width(120)
                    TableColumn("Status", value: \.phase).width(80)
                    TableColumn("Ready", value: \.ready).width(50)
                    TableColumn("Restarts") { pod in Text("\(pod.restarts)") }.width(64)
                }
                .standardRows()
                .frame(minHeight: 180, idealHeight: min(420, CGFloat(pods.count) * RowSize.height + 35))
                if let pod = pods.first(where: { $0.id == selection }) {
                    Text("\(pod.namespace)/\(pod.name) · \(pod.phase) · \(pod.ready) ready · \(pod.restarts) restarts")
                        .font(.callout).textSelection(.enabled)
                }
            }
        }
    }
}
