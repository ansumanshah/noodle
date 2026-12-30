import SwiftUI

/// A page's toolbar button. Pages publish these with `.pageActions`; `WindowToolbar` draws them in its trailing group, so
/// order, size and spacing are owned in one place instead of each page adding its own `ToolbarItem`.
struct PageAction: Identifiable {
    /// Also the accessibility identifier, prefixed `toolbar-`.
    let id: String
    let title: LocalizedStringKey
    let symbol: String
    var iconOnly = true
    var disabled = false
    var help: LocalizedStringKey?
    /// Actions with the same label can target different pages. Always use the current closure.
    let run: @MainActor () -> Void
}

struct PageActionsKey: PreferenceKey {
    static var defaultValue: [PageAction] { [] }
    static func reduce(value: inout [PageAction], nextValue: () -> [PageAction]) { value += nextValue() }
}

extension View {
    func pageActions(_ actions: [PageAction]) -> some View { preference(key: PageActionsKey.self, value: actions) }
}
