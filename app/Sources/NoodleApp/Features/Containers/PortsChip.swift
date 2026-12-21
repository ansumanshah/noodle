import SwiftUI

/// The `+N` beside a row's port: a menu of every published port, each with Open in Browser and Copy Link.
/// The row itself still selects to open details; only this chip opens the menu.
struct PortsChip: View {
    let env: AppEnvironment
    let container: ContainerSummary

    var body: some View {
        let links = PortLinks.links(container, name: env.containers.names.link(for: container))
        let extra = PortLinks.extraCount(links)
        if extra > 0 {
            Menu {
                ForEach(links) { link in
                    Section(link.title) {
                        Button("Open in Browser", systemImage: "arrow.up.forward.square") {
                            if let url = link.url { NSWorkspace.shared.open(url) }
                        }
                        .disabled(!link.opens || !env.connection.isUp)
                        Button("Copy Link", systemImage: "doc.on.doc") {
                            copyToPasteboard(link.url?.absoluteString ?? link.title)
                        }
                    }
                }
            } label: {
                Text(verbatim: "+\(extra)").font(.caption.monospacedDigit())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .hoverFill().foregroundStyle(.tint)
            .accessibilityLabel(Text(verbatim: "All \(links.count) ports of \(container.name)"))
            .help("Show all \(links.count) ports")
        }
    }
}
