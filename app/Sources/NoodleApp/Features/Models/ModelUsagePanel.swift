import SwiftUI

/// The model's usage at a glance, like Claude's usage popover: one label per row, a thin bar and a value.
/// Rows the runtime gives no figure for are left out.
struct ModelUsagePanel: View {
    let usage: ModelUsage
    /// Puts the idle Linux VM to sleep and returns what happened, in plain words. Nil hides the button.
    var freeMemory: (() async -> String)?
    /// Why the VM cannot sleep now (containers running); disables the button and says so.
    var freeBlocked: String?
    /// Starts the model again; nil hides the button.
    var restart: (() async -> Void)?
    @State private var freeing = false
    @State private var restarting = false
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if let row = usage.context { line("Context", row, help: "Tokens in this chat out of the model's context window") }
            if let speed = usage.speed {
                header("Speed", speed, level: .normal)
                    .help("Last reply: time to first token, prompt and writing speed")
            }
            if let cache = usage.cache { cacheSection(cache) }
            if let row = usage.gpu {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    line("GPU", row, help: "Layers whose experts run on the GPU; the rest run on the CPU")
                    if let bytes = usage.gpuShortfall { gpuNote(bytes) }
                }
            }
            if let memory = usage.memory { memorySection(memory) } else { header("Memory", "—", level: .normal) }
        }
        .motion(Motion.standard, value: usage.cache)
        .padding(Space.panel)
        .frame(width: FooterChipPopover.width)
    }

    private func header(_ label: LocalizedStringKey, _ value: String, level: ModelUsage.Level) -> some View {
        HStack(spacing: Space.s) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: Space.s)
            Text(verbatim: value).monospacedDigit().foregroundStyle(level.text).lineLimit(1)
                .contentTransition(.numericText())
        }
        .font(.caption)
        .motion(Motion.snappy, value: level)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue([value, level.spoken].compactMap { $0 }.joined(separator: ", "))
    }

    private func line(_ label: LocalizedStringKey, _ row: ModelUsage.Row, help: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            header(label, row.value, level: row.level)
            ModelUsageBar(segments: [(row.fraction, row.level.fill)])
        }
        .help(help)
    }

    private func cacheSection(_ cache: ModelUsage.Cache) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            if let row = cache.reused {
                line("Cache", row, help: "Last request: how much of the chat the model did not have to read again")
            } else { header("Cache", String(localized: "No reply yet"), level: .normal) }
            if let saved = cache.saved { cacheNote(saved) }
            if let disk = cache.disk {
                cacheNote(disk).help("Chats that models have read stay on disk, so they can be picked up again later. Clear them in Settings, Models.")
            }
        }
    }

    /// What it takes to run the whole model on the GPU, and the button once there is room.
    @ViewBuilder private func gpuNote(_ shortfall: UInt64) -> some View {
        if shortfall > 0 {
            cacheNote(String(localized: "Free \(Fmt.bytes(Int(clamping: shortfall))) more and restart the model to run it all on the GPU"))
                .fixedSize(horizontal: false, vertical: true)
        } else {
            cacheNote(String(localized: "There is room to run it all on the GPU now")).fixedSize(horizontal: false, vertical: true)
            if let restart {
                Button("Restart Model") {
                    restarting = true
                    Task { await restart(); restarting = false }
                }
                .buttonStyle(.neutralAction).controlSize(.small).disabled(restarting)
                .help("Stops the model and starts it again. Your chat stays.")
            }
        }
    }

    private func cacheNote(_ text: String) -> some View {
        Text(verbatim: text).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            .contentTransition(.numericText())
    }

    private func memorySection(_ memory: ModelUsage.Memory) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            header("Memory", memory.text, level: memory.level)
                .help("Memory the model and the Linux VM hold, out of this Mac's memory")
            ModelUsageBar(segments: [(memory.share(memory.model), memory.level == .normal ? WorkspaceStyle.models.base : memory.level.fill),
                                     (memory.share(memory.vm), WorkspaceStyle.containers.base)])
            if let freeMemory {
                HStack(spacing: Space.s) {
                    Button("Free Memory") {
                        freeing = true
                        Task {
                            let result = await freeMemory()
                            note = result
                            freeing = false
                            AccessibilityNotification.Announcement(result).post()
                        }
                    }
                    .buttonStyle(.neutralAction).controlSize(.small).disabled(freeing || freeBlocked != nil)
                    .help(freeBlocked ?? String(localized: "Put the Linux VM to sleep while no container runs"))
                    if let text = freeBlocked ?? note {
                        Text(verbatim: text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .padding(.top, Space.xxs)
            }
        }
    }
}

/// A thin capsule track holding segments side by side; widths spring between readings (a fade with Reduce Motion).
struct ModelUsageBar: View {
    let segments: [(Double, Color)]

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                ForEach(segments.indices, id: \.self) { i in
                    Rectangle().fill(segments[i].1)
                        .frame(width: proxy.size.width * min(max(segments[i].0, 0), 1))
                }
            }
            .clipShape(Capsule())
            .motion(Motion.standard, value: segments.map(\.0))
        }
        .frame(height: Space.xs)
        .background(Capsule().fill(Color.secondary.opacity(0.15)))
        .accessibilityHidden(true)
    }
}

extension ModelUsage.Level {
    var fill: Color {
        switch self {
        case .normal: WorkspaceStyle.models.base
        case .warning: Status.warning
        case .critical: Status.stopped
        }
    }

    var text: AnyShapeStyle { self == .normal ? AnyShapeStyle(.primary) : AnyShapeStyle(Status.ink(fill)) }
}
