import SwiftUI
import Observation

/// The four steps in the assistant's left column. Tools appear only when docker must be downloaded, import only when another engine has items.
enum SetupStep: Int, CaseIterable, Identifiable {
    case engine, tools, importItems, first
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .tools: String(localized: "Docker Tools")
        case .engine: String(localized: "Default Engine")
        case .importItems: String(localized: "Import")
        case .first: String(localized: "First Container")
        }
    }

    static func of(_ stage: SetupStage) -> SetupStep {
        switch stage {
        case .plan, .download: .tools
        case .detect, .engine: .engine
        case .importChoice, .importing: .importItems
        default: .first
        }
    }
}
