import Foundation

// Outside main.swift so they are set on first use: every Docker API call reads the agent's plist, in tests too.
let env = ProcessInfo.processInfo.environment
/// Keep in sync with the desktop launcher. Tests that use the real launchd set a label of their own.
let agentLabel = env["NOODLE_AGENT_LABEL"].flatMap { $0.isEmpty ? nil : $0 } ?? "dev.getnoodle.noodled"
let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
let plistURL = URL(fileURLWithPath: home).appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")
