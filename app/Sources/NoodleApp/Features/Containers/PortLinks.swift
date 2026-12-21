import Foundation

/// One entry of the row's ports menu: the local name, or one published port.
struct PortLink: Identifiable, Equatable {
    let id: String
    /// `web.localhost`, `localhost:8080`, `192.168.1.5:8080`, or `localhost:53/udp` for a port a browser cannot open.
    let title: String
    let url: URL?
    /// Only the name and TCP ports serve a browser.
    var opens: Bool { url != nil }
}

enum PortLinks {
    /// The local name first, as its own entry, then every port a running container publishes, in port order.
    static func links(_ container: ContainerSummary, name: (host: String, url: URL)?) -> [PortLink] {
        let named = name.map { [PortLink(id: "name", title: label($0.url), url: $0.url)] } ?? []
        return named + container.openablePorts.compactMap { link($0) }
    }

    static func link(_ p: PortMapping) -> PortLink? {
        guard let number = p.publicPort else { return nil }
        let address = host(p.ip)
        guard p.type == "tcp" else { return PortLink(id: p.id, title: "\(address):\(number)/\(p.type)", url: nil) }
        let scheme = [443, 8443].contains(p.privatePort) ? "https" : "http"
        return PortLink(id: p.id, title: "\(address):\(number)", url: URL(string: "\(scheme)://\(address):\(number)"))
    }

    /// A port bound to every address or to loopback opens on `localhost`; one bound to a single address opens there.
    static func host(_ ip: String?) -> String {
        guard let ip, !["", "0.0.0.0", "::", "::1"].contains(ip), !ip.hasPrefix("127.") else { return "localhost" }
        return ip.contains(":") ? "[\(ip)]" : ip
    }

    /// What the `+N` chip counts: every entry after the one the row shows.
    static func extraCount(_ links: [PortLink]) -> Int { max(0, links.count - 1) }

    /// `http://web.localhost:8080` reads as `web.localhost:8080`.
    static func label(_ url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        return url.port.map { "\(host):\($0)" } ?? host
    }
}
