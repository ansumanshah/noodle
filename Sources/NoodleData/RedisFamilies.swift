import Foundation

/// Redis has keys and no tables. `user:42` and `user:43` are two rows of `user`, and `user:42:cart` is a row of `user_cart`.
/// Which part of a key is a name and which is an id is worked out from the keys themselves. When in doubt it is an id, because names of tables are shown to Claude.
struct RedisFamilies: Sendable, Equatable {
    /// For keys without any name in them.
    static let rest = "keys"

    private struct Level: Sendable, Equatable {
        var names: [String: Level] = [:]
        /// Words a key ends with under many ids: the `cart` of `user:42:cart`.
        var endings: Set<String> = []
        var ids: [Level] = []
    }
    private final class Node { var inside: [String: Node] = [:]; var ends = false }
    private let top: Level

    init(_ keys: some Sequence<String>) {
        let root = Node()
        for key in keys {
            var node = root
            for part in Self.parts(key) {
                let next = node.inside[part] ?? Node()
                node.inside[part] = next
                node = next
            }
            node.ends = true
        }
        top = Self.learn([root], after: nil)
    }

    static func parts(_ key: String) -> [String] { key.split(separator: ":", omittingEmptySubsequences: false).map(String.init) }

    private static func learn(_ nodes: [Node], after name: String?) -> Level {
        var level = Level(), inside: [String: [Node]] = [:]
        for node in nodes { for (part, next) in node.inside { inside[part, default: []].append(next) } }
        guard !inside.isEmpty else { return level }
        // The word after `user` is a user, whatever it looks like.
        let isPerson = name.map(isAboutPeople) ?? false
        var ids: [Node] = [], words: [(String, [Node])] = []
        for (part, next) in inside {
            if nodes.count > 1, next.count(where: \.ends) > 1, !isID(part) { level.endings.insert(part) }
            let onward = next.filter { !$0.inside.isEmpty }
            if onward.isEmpty { continue }
            if isID(part) || isPerson, !(nodes.count > 1 && next.count > 1) { ids += onward } else { words.append((part, onward)) }
        }
        if words.count > 40 { ids += words.flatMap(\.1); words = [] }
        let people = Self.people(words)
        ids += words.filter { people.contains($0.0) }.flatMap(\.1)
        words.removeAll { people.contains($0.0) }
        for (part, next) in words { level.names[part] = learn(next, after: part) }
        if !ids.isEmpty { level.ids = [learn(ids, after: nil)] }
        return level
    }

    /// `ann:cart` and `bob:cart` are two people with a cart. `online:ann` and `online:bob` are one list of people. `users:1` and `orders:1` are not the same thing.
    private static func people(_ words: [(String, [Node])]) -> Set<String> {
        var unsure: [String: Set<String>] = [:], shared: [String: Int] = [:]
        for (word, next) in words where !isAboutPeople(word) {
            let inside = Set(next.flatMap(\.inside.keys))
            if !inside.contains(where: isID) { unsure[word] = inside }
        }
        for inside in unsure.values { for part in inside { shared[part, default: 0] += 1 } }
        let same = Set(shared.filter { $0.value > 1 }.keys), found = unsure.filter { !$0.value.isDisjoint(with: same) }
        guard found.count >= max(2, same.count) else { return [] }
        // One without a cart may be a person too, unless people are what is in it.
        return Set(unsure.filter { found[$0.key] != nil || $0.value.isDisjoint(with: found.keys) }.keys)
    }
    private static func isAboutPeople(_ name: String) -> Bool { DataSchema.isPersonal(name) || DataSchema.peopleNames.contains(name.lowercased()) }

    static func isID(_ part: String) -> Bool { part.isEmpty || part.count > 40 || part.count(where: \.isNumber) * 3 >= part.count || DocumentField.isData(part) }

    /// The table a key is in, and what tells it apart there.
    func place(_ key: String) -> (table: String, id: String) {
        var names: [String] = [], ids: [String] = [], level: Level? = top
        let parts = Self.parts(key)
        for (i, part) in parts.enumerated() {
            if i == parts.count - 1 {
                if level?.endings.contains(part) == true { names.append(part) } else { ids.append(part) }
            } else if let next = level?.names[part] {
                names.append(part)
                level = next
            } else {
                ids.append(part)
                level = level?.ids.first
            }
        }
        return (names.isEmpty ? Self.rest : names.joined(separator: "_"), ids.joined(separator: ":"))
    }
}
