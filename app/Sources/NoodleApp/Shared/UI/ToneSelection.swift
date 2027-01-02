import AppKit
import SwiftUI

extension View {
    /// Selected rows of a `List` or `Table` in the page's tone, as in every other list, never the system blue.
    /// Selecting stays AppKit's: arrow keys, Shift and Command work as before.
    func toneSelection(_ selection: some Hashable) -> some View { modifier(ToneSelection(selection: selection)) }
}

private struct ToneSelection: ViewModifier {
    /// New each time the page draws its rows. AppKit says nothing when rows above the selected one come, go or fold,
    /// and the fill would stay behind on the wrong row.
    private let pass = UUID()
    /// SwiftUI's table does not always post AppKit's selection notification; a new value here redraws the fills.
    let selection: AnyHashable
    @Environment(\.productTone) private var tone

    init(selection: some Hashable) { self.selection = AnyHashable(selection) }

    func body(content: Content) -> some View {
        content.background(ToneSelectionReader(fill: NSColor(tone.soft), selection: selection, pass: pass).accessibilityHidden(true))
    }
}

private struct ToneSelectionReader: NSViewRepresentable {
    let fill: NSColor
    let selection: AnyHashable
    let pass: UUID
    func makeNSView(context _: Context) -> ToneSelectionBridge { ToneSelectionBridge() }
    func updateNSView(_ view: ToneSelectionBridge, context _: Context) {
        view.fills.color = fill
        view.attach()
    }
}

/// Finds the table SwiftUI made in the same place, turns its own highlight off and has the fills drawn instead.
final class ToneSelectionBridge: NSView {
    let fills = ToneSelectionFills()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attach()
    }
    override func layout() {
        super.layout()
        attach()
    }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    /// After this pass: the table may not be in the window yet.
    func attach() {
        Task { @MainActor [weak self] in
            guard let self, window != nil, let table = table() else { return }
            fills.follow(table)
        }
    }

    private func table() -> NSTableView? {
        let middle = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
        var parent = superview
        while let view = parent {
            if let found = Self.tables(in: view).first(where: {
                guard let scroll = $0.enclosingScrollView else { return false }
                return scroll.convert(scroll.bounds, to: nil).contains(middle)
            }) { return found }
            parent = view.superview
        }
        return nil
    }

    private static func tables(in view: NSView) -> [NSTableView] {
        if let table = view as? NSTableView { return [table] }
        return view.subviews.flatMap(tables(in:))
    }
}

/// Keeps one fill in each selected row, under its cells. AppKit reuses row views while scrolling, so every visible row is checked.
@MainActor final class ToneSelectionFills: NSObject {
    var color = NSColor.clear
    private weak var table: NSTableView?
    private var settling = false

    func follow(_ next: NSTableView) {
        next.selectionHighlightStyle = .none
        if table !== next {
            let center = NotificationCenter.default
            center.removeObserver(self)
            table = next
            next.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(refresh), name: NSTableView.selectionDidChangeNotification, object: next)
            center.addObserver(self, selector: #selector(refresh), name: NSView.frameDidChangeNotification, object: next)
            if let clip = next.enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                center.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: clip)
            }
        }
        refresh()
    }

    /// Now, for the rows already there, and again once the table has made the rest: it tells us of a change before it does.
    @objc private func refresh() {
        fill()
        guard !settling else { return }
        settling = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            settling = false
            guard let table else { return }
            let visible = table.rows(in: table.visibleRect)
            for row in table.selectedRowIndexes where visible.contains(row) && row < table.numberOfRows {
                _ = table.rowView(atRow: row, makeIfNecessary: true)
            }
            fill()
        }
    }

    private func fill() {
        guard let table else { return }
        let selected = table.selectedRowIndexes
        table.enumerateAvailableRowViews { row, index in
            let old = row.subviews.first { $0 is ToneSelectionFill } as? ToneSelectionFill
            guard selected.contains(index) else { old?.removeFromSuperview(); return }
            let fill = old ?? ToneSelectionFill(frame: row.bounds)
            fill.color = color
            if old == nil { row.addSubview(fill, positioned: .below, relativeTo: nil) }
        }
    }
}

final class ToneSelectionFill: NSView {
    var color = NSColor.clear { didSet { if color != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
    }
    @available(*, unavailable) required init?(coder _: NSCoder) { nil }

    override func hitTest(_: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func draw(_: NSRect) {
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Radius.control, yRadius: Radius.control).fill()
    }
}
