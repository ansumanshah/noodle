import SwiftUI
import Observation

enum SetupStage: Int, Equatable {
    case detect, engine, plan, download, importChoice, install, importing, container, done, failed
}
