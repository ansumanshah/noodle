import AppKit
import SwiftUI

/// Rows and columns, whatever they hold. AppKit draws it: only the rows in view exist, so a long table scrolls like a short one.
struct RowGrid: NSViewRepresentable {
    struct Column: Equatable { var name: String; var tip = ""; var isNumber = false; var sorts = true }
    struct Cell: Equatable {
        enum Look { case plain, number, link, empty }
        var text: String
        var look = Look.plain
    }
    /// Another name means other columns, measured again.
    let name: String
    let columns: [Column]
    let count: Int
    /// Goes up when the rows are other ones, not when more arrive.
    let round: Int
    let cell: (_ row: Int, _ column: Int) -> Cell
    var order: (column: String, ascending: Bool)?
    var selected: Int?
    let tone: WorkspaceStyle.Tone
    var sort: (String, Bool) -> Void = { _, _ in }
    var select: (Int?) -> Void = { _ in }
    var reachedEnd: () -> Void = {}

    static let rowHeight: CGFloat = RowSize.height
    private static let inset = Space.page - Space.s

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = NSTableView()
        view.style = .plain
        view.backgroundColor = .clear
        view.rowHeight = Self.rowHeight
        view.intercellSpacing = NSSize(width: Space.panel, height: 0)
        view.gridStyleMask = []
        view.columnAutoresizingStyle = .noColumnAutoresizing
        view.allowsColumnReordering = false
        view.allowsEmptySelection = true
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        view.headerView = RowGridHeader(frame: NSRect(x: 0, y: 0, width: 0, height: Self.rowHeight))
        view.cornerView = nil
        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: Self.inset, bottom: Space.m, right: Self.inset)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTableView else { return }
        context.coordinator.update(self, view)
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private var grid: RowGrid
        private var made: (name: String, columns: [Column])?
        private var count = -1, round = -1
        private var isUpdating = false
        private var ink = NSColor.labelColor, fill = NSColor.clear

        init(_ grid: RowGrid) { self.grid = grid }

        func update(_ next: RowGrid, _ view: NSTableView) {
            if made?.name != next.name { view.setAccessibilityLabel(next.name) }
            grid = next
            (ink, fill) = (NSColor(next.tone.ink), NSColor(next.tone.soft))
            isUpdating = true
            defer { isUpdating = false }
            if made?.name != next.name || made?.columns != next.columns || (round != next.round && count < 1) { makeColumns(view); (made, round) = ((next.name, next.columns), -1) }
            if round != next.round {
                view.reloadData()
                if round >= 0 { view.scrollRowToVisible(0) }
            } else if count < next.count {
                view.insertRows(at: IndexSet(max(0, count)..<next.count))
            } else if count != next.count { view.reloadData() }
            (count, round) = (next.count, next.round)
            let order = next.order.map { [NSSortDescriptor(key: $0.column, ascending: $0.ascending)] } ?? []
            if view.sortDescriptors != order { view.sortDescriptors = order }
            let chosen = next.selected.map { IndexSet(integer: $0) } ?? []
            if view.selectedRowIndexes != chosen { view.selectRowIndexes(chosen, byExtendingSelection: false) }
        }

        /// A column is as wide as what is in it, within reason.
        private func makeColumns(_ view: NSTableView) {
            view.tableColumns.forEach(view.removeTableColumn)
            for (i, column) in grid.columns.enumerated() {
                let made = NSTableColumn(identifier: .init(String(i)))
                made.title = column.name
                made.headerToolTip = column.tip.isEmpty ? nil : column.tip
                if column.sorts { made.sortDescriptorPrototype = NSSortDescriptor(key: column.name, ascending: false) }
                let texts = [column.name + "   "] + (0..<min(40, grid.count)).map { grid.cell($0, i).text }
                let widest = texts.map { NSString(string: String($0.prefix(60))).size(withAttributes: [.font: RowGrid.font(.plain)]).width }.max() ?? 0
                made.width = min(260, max(56, widest.rounded(.up) + Space.s))
                made.minWidth = 44
                made.headerCell.alignment = column.isNumber ? .right : .left
                view.addTableColumn(made)
            }
        }

        func numberOfRows(in _: NSTableView) -> Int { grid.count }

        func tableView(_ view: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, let i = Int(column.identifier.rawValue), (0..<grid.count).contains(row), grid.columns.indices.contains(i) else { return nil }
            let label = view.makeView(withIdentifier: .init("cell"), owner: nil) as? RowGridCell ?? {
                let made = RowGridCell()
                made.identifier = .init("cell")
                return made
            }()
            label.show(grid.cell(row, i), ink: ink, alignRight: grid.columns[i].isNumber)
            return label
        }

        func tableView(_ view: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
            let row = view.makeView(withIdentifier: .init("row"), owner: nil) as? RowGridRow ?? RowGridRow()
            row.identifier = .init("row")
            row.fill = fill
            return row
        }

        func tableView(_: NSTableView, didAdd _: NSTableRowView, forRow row: Int) {
            if row >= grid.count - 20 { DispatchQueue.main.async { [grid] in grid.reachedEnd() } }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let view = notification.object as? NSTableView else { return }
            grid.select(view.selectedRow < 0 ? nil : view.selectedRow)
        }

        func tableView(_ view: NSTableView, sortDescriptorsDidChange _: [NSSortDescriptor]) {
            guard !isUpdating, let by = view.sortDescriptors.first, let key = by.key else { return }
            grid.sort(key, by.ascending)
        }
    }

    static func font(_ look: Cell.Look) -> NSFont { look == .number || look == .link ? digits : plain }
    private static let plain = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let digits = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    fileprivate static let lineHeight = (plain.ascender - plain.descender + plain.leading).rounded(.up)
    fileprivate static let leading = paragraph(.left), trailing = paragraph(.right)
    private static func paragraph(_ alignment: NSTextAlignment) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        (style.alignment, style.lineBreakMode) = (alignment, .byTruncatingTail)
        return style
    }
}

/// Names only: no dividers and no line under them. The sorted column has an arrow and darker text.
private final class RowGridHeader: NSTableHeaderView {
    override func draw(_: NSRect) {
        guard let table = tableView else { return }
        let sorted = table.sortDescriptors.first
        for (i, column) in table.tableColumns.enumerated() {
            let frame = headerRect(ofColumn: i).insetBy(dx: table.intercellSpacing.width / 2, dy: 0), isSorted = sorted?.key == column.title && column.sortDescriptorPrototype != nil
            let style = NSMutableParagraphStyle()
            style.alignment = column.headerCell.alignment
            style.lineBreakMode = .byTruncatingTail
            let arrow = isSorted ? sorted?.ascending == true ? " ↑" : " ↓" : ""
            let text = NSAttributedString(string: column.title + arrow, attributes: [
                .font: NSFont.preferredFont(forTextStyle: .callout), .foregroundColor: isSorted ? NSColor.labelColor : .secondaryLabelColor, .paragraphStyle: style])
            let height = text.size().height
            text.draw(in: NSRect(x: frame.minX, y: frame.midY - height / 2, width: frame.width, height: height))
        }
    }
}

/// Draws its own text. A text field with layout rules in every cell costs more than the text.
private final class RowGridCell: NSView {
    private var cell = RowGrid.Cell(text: "")
    private var ink = NSColor.labelColor
    private var alignRight = false

    override var isFlipped: Bool { true }

    func show(_ next: RowGrid.Cell, ink: NSColor, alignRight: Bool) {
        guard next != cell || ink != self.ink || alignRight != self.alignRight else { return }
        (cell, self.ink, self.alignRight) = (next, ink, alignRight)
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        guard !cell.text.isEmpty else { return }
        let color: NSColor = switch cell.look {
        case .link: ink
        case .empty: .tertiaryLabelColor
        default: .labelColor
        }
        let font = RowGrid.font(cell.look), height = RowGrid.lineHeight
        // Nobody reads the end of a long text in a cell, so it is not laid out.
        let shown = cell.text.utf8.count > 300 ? String(cell.text.prefix(300)) : cell.text
        (shown as NSString).draw(with: NSRect(x: 0, y: ((bounds.height - height) / 2).rounded(), width: bounds.width, height: height),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                 attributes: [.font: font, .foregroundColor: color, .paragraphStyle: alignRight ? RowGrid.trailing : RowGrid.leading])
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { cell.text }
}

/// The page's own selection: a soft rounded fill, never the system blue, and the text keeps its colour.
private final class RowGridRow: NSTableRowView {
    var fill = NSColor.clear
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    /// One picture per row, not one per cell.
    override init(frame: NSRect) {
        super.init(frame: frame)
        canDrawSubviewsIntoLayer = true
    }
    @available(*, unavailable) required init?(coder _: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override var isSelected: Bool { didSet { needsDisplay = true } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with _: NSEvent) { hovered = true }
    override func mouseExited(with _: NSEvent) { hovered = false }
    override func drawSelection(in _: NSRect) {}
    override func drawBackground(in _: NSRect) {
        guard isSelected || hovered else { return }
        (isSelected ? fill : NSColor.labelColor.withAlphaComponent(0.04)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Radius.control, yRadius: Radius.control).fill()
    }
}
