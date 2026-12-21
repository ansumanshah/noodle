import Foundation
import NoodleCore

/// The app's translatable wording for the shared suggestion rules. NoodleCore keeps the English, which the CLI prints.
extension DockerfileRule {
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .unpinnedBase: "Base image has no version"
        case .largeBase: "Smaller base image available"
        case .copyBeforeInstall: "Code copied before dependencies install"
        case .packageCleanup: "Package files left in the image"
        case .installRecommends: "Extra recommended packages installed"
        case .splitInstall: "Packages installed in several steps"
        case .updateAlone: "Package list update in its own step"
        case .dockerignore: "Build sends files it does not need"
        case .singleStage: "Build tools ship in the image"
        case .cacheMount: "Downloads repeat on every build"
        case .runsAsRoot: "Container runs as root"
        case .addInsteadOfCopy: "ADD where COPY does the job"
        case .secretInBuild: "Secret stored in the image"
        case .shellForm: "Command runs through a shell"
        }
    }
}

extension DockerfileFinding {
    /// Looked up by its English text: a translation applies once the catalog has that sentence, else English shows.
    var localizedReason: String { String(localized: String.LocalizationValue(reason)) }
}
