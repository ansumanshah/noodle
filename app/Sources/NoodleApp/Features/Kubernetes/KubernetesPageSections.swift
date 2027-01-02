import SwiftUI

struct KubernetesPorts: View {
    let snapshot: KubernetesSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ports").font(.headline)
            Text(verbatim: String(localized: "API server: \("https://127.0.0.1:\(snapshot.apiPort)")"))
                .font(.callout.monospaced()).unhyphenated().textSelection(.enabled)
            Text(snapshot.running ? "LoadBalancer and NodePort services are forwarded to this Mac on these ports:"
                 : "LoadBalancer and NodePort services are forwarded to this Mac on these ports when the cluster runs:")
                .font(.callout).foregroundStyle(.secondary)
            if snapshot.ports.isEmpty {
                Text("No service ports forwarded.").foregroundStyle(.secondary)
            } else {
                Text(verbatim: Self.summary(snapshot.ports)).font(.callout.monospaced()).unhyphenated().textSelection(.enabled)
            }
        }
    }

    /// The first few ports, then how many more: "3000, 3001, 4000 and 18 more".
    static func summary(_ ports: [Int], shown: Int = 4) -> String {
        let head = ports.prefix(shown).map(String.init).joined(separator: ", ")
        let rest = ports.count - shown
        return rest > 0 ? String(localized: "\(head) and \(rest) more") : head
    }
}

struct KubernetesPods: View {
    let pods: [KubernetesPod]
    let error: String
    let running: Bool
    /// True when the cluster has pods, so an empty list means the search hid them all.
    var filtered = false
    @Binding var selection: KubernetesPod.ID?
    @State private var narrow = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pods · All namespaces").font(.headline)
            if !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Status.warningInk).textSelection(.enabled)
            } else if pods.isEmpty && filtered {
                Text("No pods match.").foregroundStyle(.secondary)
            } else if pods.isEmpty {
                Text(running ? "No pods in this cluster." : "Start Kubernetes to see pods.").foregroundStyle(.secondary)
            } else {
                // Plain rows, not a Table or List: the page already scrolls, and Table's header hairline ran wider than its rows.
                VStack(alignment: .leading, spacing: 0) {
                    PodColumns(name: String(localized: "Name"), namespace: String(localized: "Namespace"), status: String(localized: "Status"),
                               ready: String(localized: "Ready"), restarts: String(localized: "Restarts"), narrow: narrow)
                        .foregroundStyle(.secondary).font(.callout)
                        .padding(.horizontal, Space.s).padding(.bottom, Space.xxs)
                    ForEach(pods) { pod in
                        PodColumns(name: pod.name, namespace: pod.namespace, status: pod.phase, ready: pod.ready, restarts: "\(pod.restarts)", narrow: narrow)
                            .frame(minHeight: RowSize.height - 2 * Space.xxs)
                            .selectableRow(selected: selection == pod.id) { selection = pod.id }
                    }
                }
                .selectionKeys(pods.map(\.id), selection: $selection)
                .padding(.horizontal, -Space.s)
                .trackNarrow($narrow, below: 520)
                if let pod = pods.first(where: { $0.id == selection }) {
                    Text("\(pod.namespace)/\(pod.name) · \(pod.phase) · \(pod.ready) ready · \(pod.restarts) restarts")
                        .font(.callout).textSelection(.enabled)
                }
            }
        }
    }
}

// MARK: - Pod row

/// One pods row, also used for the header, so header and rows share column widths. Name takes what the fixed columns leave.
private struct PodColumns: View {
    let name: String, namespace: String, status: String, ready: String, restarts: String
    /// The name needs the room in a small window. The line under the list still says everything about the selected pod.
    let narrow: Bool

    var body: some View {
        HStack(spacing: Space.m) {
            Text(name).frame(maxWidth: .infinity, alignment: .leading).truncationMode(.middle)
            if !narrow { Text(namespace).frame(width: 120, alignment: .leading) }
            Text(status).frame(width: 80, alignment: .leading)
            Text(ready).frame(width: 50, alignment: .leading)
            if !narrow { Text(restarts).monospacedDigit().frame(width: 64, alignment: .trailing) }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}
