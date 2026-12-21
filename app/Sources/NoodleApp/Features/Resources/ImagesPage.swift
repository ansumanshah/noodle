import SwiftUI

struct ImagesPage: View {
    /// Both fit beside the widest sidebar at the minimum window (MinimumWindowLayoutTests).
    static let listMinWidth: CGFloat = 180
    static let panelMinWidth: CGFloat = 250
    let env: AppEnvironment
    @State private var selection: Set<String> = []
    @State private var showPull = false
    @State private var narrow = false
    @State private var expanded: Set<String> = []
    @AppStorage("imagesGroupedByRepository") private var grouped = true

    var body: some View {
        @Bindable var model = env.images
        let q = env.nav.search.trimmingCharacters(in: .whitespaces)
        let rows = visibleRows
        let open = openGroups(rows)
        let tagIDs = ImageGrouping.tagIDs(ImageGrouping.shown(selection, in: rows, expanded: open), in: rows)
        let selectedImage = tagIDs.count == 1 ? ImageGrouping.image(for: tagIDs[0], in: rows) : nil
        HStack(spacing: 0) {
            ResourceShell(env: env, loaded: model.loaded, isEmpty: model.items.isEmpty, search: q, noMatches: rows.isEmpty,
                          empty: ResourceEmpty(symbol: "square.3.layers.3d", title: "No images",
                                               message: "Pull one from Docker Hub or any registry. Images you build or pull from the terminal show up here too.",
                                               action: showPull ? nil : ("Pull Image", env.demo, { showPull = true })),
                          summary: Fmt.count(model.items.count, "image"), error: $model.actionError) {
                ImagesTable(rows: ImageGrouping.visible(rows, expanded: open),
                            selection: $selection, narrow: $narrow, grouped: $grouped,
                            compact: narrow || showPull || selectedImage != nil, toggle: toggle, confirm: confirm)
            }
            .frame(minWidth: Self.listMinWidth, maxWidth: .infinity, maxHeight: .infinity)
            if showPull || selectedImage != nil {
                Divider()
                Group {
                    if showPull {
                        ImagePullPanel(env: env) { showPull = false }
                    } else if let image = selectedImage {
                        ImageInspector(env: env, image: image) { selection.removeAll() }
                            .id(image.id)
                    }
                }
                .frame(minWidth: Self.panelMinWidth, idealWidth: 340, maxWidth: 380, maxHeight: .infinity)
            }
        }
        .onChange(of: selection) { _, selection in if !selection.isEmpty { showPull = false } }
        // Hidden or deleted rows leave the selection, so Delete never reaches a tag that is not on screen.
        .onChange(of: q) { prune() }
        .onChange(of: expanded) { prune() }
        .onChange(of: grouped) { prune() }
        .onChange(of: model.items) { prune() }
        .pageActions([
            PageAction(id: "pull-image", title: "Pull Image", symbol: "arrow.down.circle", disabled: env.demo || showPull) {
                selection.removeAll()
                showPull = true
            },
            PageAction(id: "group-tags", title: grouped ? "List Every Tag" : "Group by Repository",
                       symbol: grouped ? "list.bullet" : "rectangle.stack") { grouped.toggle() },
            PageAction(id: "delete", title: "Delete", symbol: "trash", disabled: selection.isEmpty) { confirm(Array(selection)) },
        ])
    }

    private var visibleRows: [ImageRow] {
        ImageGrouping.filter(ImageGrouping.rows(env.images.items, grouped: grouped), query: env.nav.search)
    }

    /// Searching opens every repository with a match.
    private func openGroups(_ rows: [ImageRow]) -> Set<String> {
        env.nav.search.trimmingCharacters(in: .whitespaces).isEmpty ? expanded : Set(rows.map(\.id))
    }

    private func prune() {
        let rows = visibleRows
        selection = ImageGrouping.shown(selection, in: rows, expanded: openGroups(rows))
    }

    private func toggle(_ ids: [String], _ open: Bool?) {
        Motion.animate(Motion.standard) {
            for id in ids where id.hasPrefix(ImageGrouping.groupPrefix) {
                if open ?? !expanded.contains(id) { expanded.insert(id) } else { expanded.remove(id) }
            }
        }
    }

    /// Deletes tags: a selected repository stands for its tags, and an image goes once its last tag does.
    private func confirm(_ all: [String]) {
        let rows = visibleRows, open = openGroups(rows)
        let onScreen = Set(ImageGrouping.visible(rows, expanded: open).map(\.id))
        env.confirmDelete(ImageGrouping.tagIDs(ImageGrouping.shown(Set(all), in: rows, expanded: open), in: rows),
                          visible: ImageGrouping.tagIDs(onScreen, in: rows), selection: $selection,
                          prompt: (title: { $0.count == 1 ? String(localized: "Delete this image?") : String(localized: "Delete \($0.count) images?") },
                                    message: String(localized: "Images used by a container can’t be deleted until the container is removed.")),
                          remove: { await env.images.remove($0) })
    }
}
