import Foundation

/// One line of the Images list: a tag, an untagged image, or a repository holding two or more tags.
/// A tag's id is its reference, so deleting it untags (the image goes with its last tag); an untagged image's id is the image id.
struct ImageRow: Identifiable, Hashable {
    let id: String
    let title: String
    let size: Int
    let created: Int
    let usedBy: Int
    /// The image behind a tag or untagged row; nil on a repository row.
    let image: ImageSummary?
    /// A repository row's tags, newest first; empty otherwise.
    var tags: [ImageRow] = []
    var nested = false

    var isGroup: Bool { image == nil }
    /// The selectable ids this row stands for: a repository row stands for its tags.
    var tagIDs: [String] { isGroup ? tags.map(\.id) : [id] }
}

enum ImageGrouping {
    /// A space never appears in an image reference, so a repository id cannot clash with a tag.
    static let groupPrefix = "repository "

    static func references(_ image: ImageSummary) -> [String] { image.repoTags.filter { $0 != "<none>:<none>" } }

    /// `ghcr.io/a/b:1` is in `ghcr.io/a/b`; a colon before the last slash is a registry port, not a tag.
    static func repository(_ reference: String) -> String {
        guard let colon = reference.lastIndex(of: ":"), !reference[colon...].contains("/") else { return reference }
        return String(reference[..<colon])
    }

    /// One row per tag, and one per untagged image titled with its short ID.
    static func tagRows(_ images: [ImageSummary]) -> [ImageRow] {
        images.flatMap { image -> [ImageRow] in
            let refs = references(image)
            if refs.isEmpty { return [row(image.id, title: image.shortID, image)] }
            return refs.map { row($0, title: $0, image) }
        }
    }

    /// Tags grouped by repository when `grouped`, sorted by name with untagged images last. A repository with one tag stays a plain tag row.
    /// Size and Used by count each image once, so two tags of one image are not added twice. Created is the newest image's.
    static func rows(_ images: [ImageSummary], grouped: Bool) -> [ImageRow] {
        let tags = tagRows(images)
        let untagged = tags.filter { $0.image.map(references)?.isEmpty ?? false }
        let tagged = tags.filter { !untagged.contains($0) }
        guard grouped else { return tagged.sorted { $0.title < $1.title } + untagged }
        let byRepository = Dictionary(grouping: tagged) { repository($0.id) }
        let top = byRepository.map { repo, members -> ImageRow in
            guard members.count > 1 else { return members[0] }
            let images = Dictionary(members.compactMap(\.image).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }).values
            let children = members.sorted { ($0.created, $1.title) > ($1.created, $0.title) }
                .map { ImageRow(id: $0.id, title: $0.title, size: $0.size, created: $0.created, usedBy: $0.usedBy, image: $0.image, nested: true) }
            return ImageRow(id: groupPrefix + repo, title: repo, size: images.reduce(0) { $0 + $1.size },
                            created: images.map(\.created).max() ?? 0, usedBy: images.reduce(0) { $0 + $1.containers },
                            image: nil, tags: children)
        }
        return top.sorted { $0.title < $1.title } + untagged
    }

    /// Keeps tags matching `query`; a repository whose name matches keeps every tag.
    static func filter(_ rows: [ImageRow], query: String) -> [ImageRow] {
        rows.compactMap { row in
            if !row.isGroup { return ListFilter.matches(query, row.title, row.image?.shortID ?? "") ? row : nil }
            if ListFilter.matches(query, row.title) { return row }
            var kept = row
            kept.tags = row.tags.filter { ListFilter.matches(query, $0.title, $0.image?.shortID ?? "") }
            return kept.tags.isEmpty ? nil : kept
        }
    }

    /// The rows the table shows: each expanded repository followed by its tags.
    static func visible(_ rows: [ImageRow], expanded: Set<String>) -> [ImageRow] {
        rows.flatMap { expanded.contains($0.id) ? [$0] + $0.tags : [$0] }
    }

    /// The selection kept to rows on screen: a tag inside a collapsed repository, or an id that is gone, drops out.
    static func shown(_ selection: Set<String>, in rows: [ImageRow], expanded: Set<String>) -> Set<String> {
        selection.intersection(visible(rows, expanded: expanded).map(\.id))
    }

    /// Selected ids as tags: a selected repository stands for all its tags.
    static func tagIDs(_ selection: Set<String>, in rows: [ImageRow]) -> [String] {
        var seen = Set<String>()
        return rows.flatMap { row in
            selection.contains(row.id) ? row.tagIDs : row.tags.filter { selection.contains($0.id) }.map(\.id)
        }.filter { seen.insert($0).inserted }
    }

    /// The image behind a tag or untagged id.
    static func image(for id: String, in rows: [ImageRow]) -> ImageSummary? {
        rows.lazy.flatMap { [$0] + $0.tags }.first { $0.id == id }?.image
    }

    private static func row(_ id: String, title: String, _ image: ImageSummary) -> ImageRow {
        ImageRow(id: id, title: title, size: image.size, created: image.created, usedBy: image.containers, image: image)
    }
}
