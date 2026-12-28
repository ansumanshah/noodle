import AppKit
import NoodleCore
import NoodleData
import SwiftUI
import Testing
@testable import NoodleApp

/// How long one frame of scrolling takes, and what the rows cost in memory. Off unless `NOODLE_GRID_SPEED` is set: a busy Mac would fail it.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["NOODLE_GRID_SPEED"] != nil)) struct RowGridSpeedTests {
    /// One frame on a 120 Hz screen.
    private static let frame = 1000.0 / 120

    private static let table: DataSchema.Table = {
        let kinds: [DataSchema.Column.Kind] = [.number, .number, .text, .text, .time, .bool, .number, .text, .time, .text, .number, .text]
        return DataSchema.Table(schema: "public", relation: "orders", columns: kinds.enumerated().map { DataSchema.Column(name: "column_\($0)", type: "", kind: $1) }, rows: 10_000)
    }()
    private static func rows(_ count: Int) -> [[JSONValue]] {
        (0..<count).map { row in
            table.columns.enumerated().map { i, column in
                switch column.kind {
                case .number: .int(Int64(row * 31 + i))
                case .bool: .bool(row % 3 == 0)
                case .time: .string("2026-\(10 + row % 3)-\(10 + row % 19) 14:\(10 + row % 50):11")
                default: .string("value \(row) of column \(i)")
                }
            }
        }
    }

    private static func footprint() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1_048_576
    }

    @Test func everyFrameOfAFastScrollFits() async throws {
        let before = Self.footprint(), rows = Self.rows(10_000), held = Self.footprint() - before, table = Self.table
        let grid = RowGrid(name: "orders", columns: table.columns.map { .init(name: $0.name, isNumber: $0.kind == .number) }, count: rows.count, round: 1,
                           cell: { row, i in .init(rows[row][i], table.columns[i], year: "2026") }, tone: WorkspaceStyle.databases)
        let clock = ContinuousClock(), size = CGSize(width: 1400, height: 900), start = clock.now
        let host = NSHostingView(rootView: grid.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let opened = (clock.now - start) / .milliseconds(1)
        func find(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first }
        let scroll = try #require(find(host)), clip = scroll.contentView
        var times: [Double] = []
        // Three rows a frame is a hard flick: 10,000 points a second.
        for step in 1...1500 {
            let began = clock.now
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: CGFloat(step) * RowGrid.rowHeight * 3))
            scroll.reflectScrolledClipView(clip)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
            times.append((clock.now - began) / .milliseconds(1))
            if step % 100 == 0 { await Task.yield() }
        }
        let sorted = times.sorted(), p50 = sorted[750], p99 = sorted[1485], worst = sorted[1499]
        print(String(format: "SPEED open %.1f ms, frame p50 %.2f p99 %.2f worst %.2f ms, late %d of 1500, rows %.1f MB, all %.1f MB", opened, p50, p99, worst,
                     times.count { $0 > Self.frame }, held, Self.footprint() - before))
        #expect(p99 < Self.frame)
        window.contentView = nil
        window.close()
    }
}
