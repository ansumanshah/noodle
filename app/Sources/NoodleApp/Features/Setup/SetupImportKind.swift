import SwiftUI
import Observation
import NoodleCore

enum SetupImportKind: String, CaseIterable {
    case images, volumes, containers

    var flag: String { "--" + rawValue }

    func count(in inventory: ImportInventory) -> Int {
        switch self {
        case .images: inventory.images
        case .volumes: inventory.volumes
        case .containers: inventory.containers
        }
    }

    var title: String {
        switch self {
        case .images: String(localized: "Tagged images")
        case .volumes: String(localized: "Volumes")
        case .containers: String(localized: "Stopped containers")
        }
    }
}
