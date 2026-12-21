import Foundation

extension Engine {
    /// Docker's event filter: each key narrows every event, whatever its type (`container=web` hides network events too).
    /// `container`, `network`, `volume` and `daemon` match the actor's ID or name by prefix; `image` matches exactly, with or without a tag.
    nonisolated static func eventMatches(_ e: EventMessage, _ f: Filters) -> Bool {
        func fuzzy(_ key: String) -> Bool {
            let wanted = f[key]
            if wanted.isEmpty { return true }
            let name = e.Actor.Attributes["name"]
            return wanted.contains { e.Actor.ID == $0 || e.Actor.ID.hasPrefix($0) || name == $0 || name?.hasPrefix($0) == true }
        }
        func untagged(_ s: String) -> String {
            guard !s.hasPrefix("sha256:"), let c = s.lastIndex(of: ":"), !s[c...].contains("/") else { return s }
            return String(s[..<c])
        }
        if !f["type"].isEmpty, !f["type"].contains(e.Type) { return false }
        // Docker matches these three by prefix, so `exec_start` finds `exec_start: sh -c ...`.
        let prefixed = f["event"].contains { ["health_status", "exec_create", "exec_start"].contains($0) }
        if !f["event"].isEmpty, !f["event"].contains(where: { e.Action == $0 || (prefixed && e.Action.hasPrefix($0)) }) { return false }
        if !f["scope"].isEmpty, !f["scope"].contains(e.scope) { return false }
        if !(fuzzy("container") && fuzzy("network") && fuzzy("volume") && fuzzy("daemon")) { return false }
        if !f["image"].isEmpty {
            let name = e.Actor.Attributes[e.Type == "image" ? "name" : "image"] ?? ""
            let candidates = [e.Actor.ID, name, untagged(e.Actor.ID), untagged(name)]
            if !f["image"].contains(where: { candidates.contains($0) }) { return false }
        }
        return f.matchLabels(e.Actor.Attributes)
    }
}
