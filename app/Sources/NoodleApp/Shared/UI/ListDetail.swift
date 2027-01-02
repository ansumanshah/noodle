import SwiftUI

/// A list beside what is selected in it. Every such page has the same list width, the same edges and the same first line.
struct ListDetail<ID: Hashable, Rows: View, Detail: View>: View {
    /// The rows' ids in order, for Up and Down.
    let ids: [ID]
    @Binding var selection: ID?
    /// `selectableRow`s.
    @ViewBuilder var rows: Rows
    @ViewBuilder var detail: Detail

    var body: some View {
        HSplitView {
            ScrollView {
                LazyVStack(spacing: Space.xxs) { rows }
                    .padding(.horizontal, Space.rowMargin).padding(.vertical, Space.s)
                    .selectionKeys(ids, selection: $selection)
            }
            .frame(minWidth: ListPane.minWidth, idealWidth: ListPane.width, maxWidth: ListPane.width, maxHeight: .infinity)
            // The split hands out its room by priority: without this a wide detail starts the list at its narrowest.
            .layoutPriority(1)
            detail.frame(minWidth: ListPane.detailMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                // Another row's details replace these at once: morphing one text into the other slides it across the page.
                .transaction(value: selection) { $0.animation = nil }
        }
        .swapsIn()
    }
}

/// Two lines in a `ListDetail` row: what it is, and one thing about it.
struct RowText: View {
    let title: String
    let detail: String
    var cut = Text.TruncationMode.tail
    /// When it started, at the end of the name's line, and how long it took, at the end of the line below.
    /// Each line makes room for its own, so a long duration does not shorten the name.
    var started: Date?
    var length = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            line(Text(title).truncationMode(cut).help(title), end: started.map { Text($0, format: .relative(presentation: .named, unitsStyle: .abbreviated)) })
            line(Text(detail).font(.callout).foregroundStyle(.secondary).monospacedDigit(), end: length.isEmpty ? nil : Text(length).monospacedDigit())
        }
        .lineLimit(1)
    }

    private func line(_ text: some View, end: Text?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            text
            if let end {
                Spacer(minLength: Space.s)
                end.font(.callout).foregroundStyle(.secondary).fixedSize()
            }
        }
    }
}

/// The name of what is selected, the same size on every page.
struct DetailTitle: View {
    let text: String
    var lines = 2

    init(_ text: String, lines: Int = 2) { (self.text, self.lines) = (text, lines) }

    var body: some View {
        Text(text).font(.title2.weight(.semibold)).lineLimit(lines).textSelection(.enabled).accessibilityAddTraits(.isHeader)
    }
}

/// The name of what is selected and what can be done with it. The actions go under the name when there is no room beside it.
struct DetailHeader<Actions: View>: View {
    let title: String
    @ViewBuilder var actions: Actions
    /// A long name wraps before it pushes the actions down.
    private static var nameWidth: CGFloat { 200 }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                DetailTitle(title).frame(minWidth: Self.nameWidth, idealWidth: Self.nameWidth, maxWidth: .infinity, alignment: .leading)
                actions.fixedSize()
            }
            VStack(alignment: .leading, spacing: Space.s) {
                DetailTitle(title)
                actions.fixedSize()
            }
        }
    }
}

extension View {
    /// The margins of a detail. Its first line sits level with the first row of the list beside it.
    func detailPadding() -> some View { padding([.horizontal, .bottom], Space.page).padding(.top, Space.m) }
}
