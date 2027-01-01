import SwiftUI

/// The Linux and macOS VM cards, shown in the status footer's popovers.
struct LinuxVMStatusCard: View {
    let connection: ConnectionModel
    let env: AppEnvironment
    var compact = false
    let useNoodle: () -> Void

    private var status: VMReadiness? { connection.vmReadiness }
    private var usage: VMReadiness.Usage? {
        guard connection.isUp, connection.transition == nil, status?.state == "running" else { return nil }
        return status?.usage
    }
    private var statusText: String { connection.vmStateText }
    private var cpuText: String {
        guard let count = usage?.cpus ?? status?.cpus ?? connection.info?.ncpu, count > 0 else { return "—" }
        if usage != nil, let percent = connection.vmCPUPercent { return String(localized: "\(String(percent))% · \(count) vCPU") }
        return String(localized: "\(count) vCPU")
    }
    private var limit: Int? {
        if let bytes = status?.memoryLimitBytes { return bytes }
        if let fallback = connection.info?.memTotal, fallback > 0 { return fallback }
        return nil
    }
    private var memoryText: String {
        guard let limit else { return "—" }
        // No usage sample yet (just booted, older daemon, demo): show the limit alone rather than "— / 4 GB".
        guard let used = usage?.memoryUsed.flatMap({ Int(exactly: $0) }) else { return Fmt.bytes(limit) }
        return Fmt.bytes(used) + " / " + Fmt.bytes(limit)
    }

    private var configuredText: String {
        let settings = connection.vmSettings
        let bytes = min(settings.memoryMiB, Int.max >> 20) << 20
        return String(localized: "\(settings.cpus) vCPU · \(Fmt.bytes(bytes))")
    }

    var body: some View {
        let c = connection
        RuntimeCard(title: String(localized: "Linux VM"), status: statusText, running: connection.vmRunningNow) {
            if compact {
                EmptyView()
            } else if connection.vmRunningNow {
                RuntimeCardRow("CPU", cpuText)
                RuntimeCardRow("Memory", memoryText).help("Estimated guest working memory and its configured limit")
                if let used = usage?.memoryUsed, let limit {
                    ProgressView(value: min(Double(used) / Double(limit), 1))
                        .controlSize(.small).accessibilityLabel("VM memory usage")
                }
            } else {
                RuntimeCardRow("Configured", configuredText)
                    .help("CPU and memory configured for the next Linux VM start.")
            }
            RuntimeCardRow("Docker CLI", connection.dockerTarget ?? "—")
                .help("Target from Docker’s saved context and this app’s environment. A shell can override it.")
            if !connection.needsSetup {
                Button(c.isUp ? "Stop" : "Start", systemImage: c.isUp ? "stop.fill" : "play.fill") {
                    guard !env.demo else { return }
                    Task { c.isUp ? await env.stopDaemon() : await env.startDaemon() }
                }
                .buttonStyle(ControlButtonStyle(tint: c.isUp ? Status.stopped : Status.running, fill: true))
                .disabled(c.transition != nil || c.retryingConnection)
                .help(c.isUp ? "Stop the containers engine" : "Start the containers engine")
            }
            if connection.isUp, connection.dockerElsewhere {
                Button("Use Noodle for docker…", action: useNoodle)
                    .buttonStyle(ControlButtonStyle(tint: .primary, fill: true))
                    .help(connection.noodleContextMissing
                          ? "Docker has no noodle context yet, so docker --context noodle fails. Add it, or make Noodle the default."
                          : "Plain docker commands go to another engine. See what changes before you switch.")
                    .transition(.opacity)
            }
        }
    }
}

struct MacVMStatusCard: View {
    let store: MacMachineStore
    var compact = false

    var body: some View {
        RuntimeCard(title: String(localized: "macOS VM"), status: store.statusText, running: store.isRunning) {
            if compact {
                EmptyView()
            } else if store.machine != nil, store.operation != .starting {
                RuntimeCardRow("CPU", store.usage?.cpuText ?? "—")
                    .help("Apple VM worker CPU. 100% equals one host core.")
                RuntimeCardRow("Host memory", store.usage?.memoryText ?? "—")
                    .help("Physical memory charged to the Apple VM worker, including its overhead.")
            } else if let profile = store.profile {
                RuntimeCardRow("Configured", String(localized: "\(profile.cpus) vCPU · \(Fmt.bytes(Int(clamping: profile.memory)))"))
            }
        }
    }
}
