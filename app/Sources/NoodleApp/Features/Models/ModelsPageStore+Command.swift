import Foundation

extension ModelsPageStore {
    enum Command: Equatable {
        case download(String)
        case start(String)
        case stop
        /// The running model again, with the address and keep-alive it has.
        case restart
        case remove(String)
        case importWeights(URL, id: String)

        var arguments: [String] {
            switch self {
            case .download(let id): ["pull", id, "--progress-json"]
            case .start(let id): ["serve", id]
            case .stop: ["stop"]
            case .restart: ["_restart"]
            case .remove(let id): ["rm", id]
            case .importWeights(let url, let id): ["import", url.path, id]
            }
        }

        var timeout: TimeInterval {
            switch self {
            case .download: 950
            case .start, .restart: 1020
            case .importWeights: 300
            case .stop, .remove: 60
            }
        }

        var failureTitle: String {
            switch self {
            case .download: String(localized: "Download failed")
            case .start: String(localized: "Couldn’t start the model")
            case .stop: String(localized: "Couldn’t stop the model")
            case .restart: String(localized: "Couldn’t restart the model")
            case .remove: String(localized: "Couldn’t remove the model")
            case .importWeights: String(localized: "Couldn’t import the model")
            }
        }

        var retry: Self? {
            switch self {
            case .download, .start, .stop, .restart: self
            case .remove, .importWeights: nil
            }
        }
    }
}

extension ModelsPageStore {
    /// Start remembers the model, so the card and chat follow it. A removed model leaves the picker on a
    /// download row, so its choice falls back to what is installed.
    func followSelection(_ command: Command) {
        switch command {
        case .start(let id): selectedModelID = id
        case .remove(let id) where selectedModelID == id: selectedModelID = nil
        default: break
        }
    }
}
