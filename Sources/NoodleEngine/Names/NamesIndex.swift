import Foundation
import NoodleCore

/// The page at `http://localhost/`: running containers grouped by Compose project, with their names and published ports.
/// Rendered per request from the engine's state, so it costs nothing while nobody asks. It is a listing of what runs on this
/// Mac, so `allows` keeps it to plain HTTP from a loopback peer naming the router itself.
enum NamesIndex {
    struct Container: Sendable, Equatable {
        var name: String
        var project: String?
        var hosts: [String]
        /// Mac-side published ports, as `127.0.0.1:8080->80/tcp`.
        var ports: [String]
        var hostPorts: [Int]
    }

    /// `NOODLE_NAMES_INDEX=0` turns the page off; the bare name then gets the usual "not served" answer.
    static var enabled: Bool { ProcessInfo.processInfo.environment["NOODLE_NAMES_INDEX"] != "0" }

    /// The router's own names. Any other Host (a DNS-rebinding domain, an IP, a container name) never gets the listing.
    static func isRouterHost(_ host: String) -> Bool { host == LocalNames.suffix || host == LocalNames.brandedSuffix }

    /// Plain HTTP only: after TLS the router sees a socket pair, not the visitor. The peer must be loopback; the listener
    /// already drops others, and the host relay refuses Noodle's ports, so containers never get here.
    static func allows(host: String, method: String, path: String, viaTLS: Bool, peerIsLoopback: Bool, enabled: Bool = Self.enabled) -> Bool {
        enabled && !viaTLS && peerIsLoopback && isRouterHost(host) && (method == "GET" || method == "HEAD")
            && (path == "/" || path.hasPrefix("/?"))
    }

    static func entries(_ containers: [ContainerRecord], names: [LocalNames.Target]) -> [Container] {
        containers.filter { $0.status == .running }.map { c in
            // Only bindings with a real Mac port, so each label stays paired with its own link.
            let bindings: [(String, String, Int)] = c.ports.sorted { $0.key < $1.key }
                .flatMap { key, list in list.compactMap { b in Int(b.HostPort).map { (key, b.HostIp, $0) } } }
            return Container(
                name: c.name, project: c.config.Labels?[LocalNames.composeProject],
                hosts: names.filter { $0.containerID == c.id }.map(\.host).sorted(),
                ports: bindings.map { "\($0.1.isEmpty ? "0.0.0.0" : $0.1):\($0.2)->\($0.0)" },
                hostPorts: bindings.map { $0.2 })
        }.sorted { ($0.project ?? "~", $0.name) < ($1.project ?? "~", $1.name) }
    }

    static func render(_ containers: [Container], routerPort: Int) -> String {
        let esc = NameRouter.escape
        let suffix = routerPort == 80 ? "" : ":\(routerPort)"
        let groups = Dictionary(grouping: containers) { $0.project ?? "" }
        let order = groups.keys.sorted { ($0.isEmpty ? "~" : $0) < ($1.isEmpty ? "~" : $1) }
        var body = "<h1>Running on this Mac</h1>"
        if containers.isEmpty { body += "<p class=\"dim\">No running containers.</p>" }
        for key in order {
            body += "<section><h2>\(key.isEmpty ? "Containers" : "Compose project " + esc(key))</h2><ul>"
            for c in groups[key] ?? [] {
                let names = c.hosts.map { "<a href=\"http://\(esc($0))\(suffix)/\">\(esc($0))</a>" }
                let ports = zip(c.ports, c.hostPorts).map { "<a href=\"http://localhost:\($1)/\">\(esc($0))</a>" }
                let detail = (names + ports).joined(separator: " ")
                body += "<li><b>\(esc(c.name))</b> \(detail.isEmpty ? "<span class=\"dim\">no web port</span>" : detail)</li>"
            }
            body += "</ul></section>"
        }
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Noodle</title>
        <meta name="viewport" content="width=device-width, initial-scale=1"><style>
        :root{color-scheme:light dark}body{font:15px/1.5 -apple-system,system-ui,sans-serif;max-width:44rem;margin:2.5rem auto;padding:0 1.25rem}
        h1{font-size:1.35rem}h2{font-size:1rem;margin:1.5rem 0 .4rem}ul{list-style:none;padding:0}li{padding:.3rem 0;border-top:1px solid #8883}
        a{margin-left:.6rem}.dim{opacity:.6}</style></head><body>\(body)</body></html>
        """
    }

    /// No scripts, frames or outside requests, and nothing cached.
    static func response(_ html: String, head: Bool) -> Data {
        let fields = [
            "HTTP/1.1 200 OK", "Content-Type: text/html; charset=utf-8", "Content-Length: \(html.utf8.count)",
            "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
            "X-Frame-Options: DENY", "X-Content-Type-Options: nosniff", "Cache-Control: no-store", "Referrer-Policy: no-referrer",
            "Connection: close", "", "",
        ]
        return Data((fields.joined(separator: "\r\n") + (head ? "" : html)).utf8)
    }
}
