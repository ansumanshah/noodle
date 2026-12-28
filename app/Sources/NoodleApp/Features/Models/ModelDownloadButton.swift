import NoodleModels
import SwiftUI

/// Download for one model. A license with limits is shown first and needs a second click; the caller sets the button style.
struct ModelDownloadButton: View {
    let model: LocalModel
    var symbol: String?
    let download: () -> Void
    @State private var asking = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if model.license?.isRestricted == true { asking = true } else { download() }
        } label: {
            if let symbol { Label("Download", systemImage: symbol) } else { Text("Download") }
        }
        .confirmationDialog(Text("Download \(model.name)?"), isPresented: $asking) {
            Button("Download", action: download)
            if let url = model.license?.url { Button("Read License") { openURL(url) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let license = model.license { Text(verbatim: [license.name, license.limitText].compactMap { $0 }.joined(separator: "\n\n")) }
        }
    }
}

extension ModelLicense {
    /// "Apache 2.0 license", for the line under a model's name.
    var label: String { isRestricted ? name : String(localized: "\(name) license") }

    var limitText: String? {
        guard isRestricted else { return nil }
        if id == Self.ltx {
            return String(localized: "Organizations with $10 million or more in yearly revenue, counting affiliates, need a paid license from Lightricks for anything beyond personal use, testing and research. Limits on use apply to everyone. Downloading it means you accept the license.")
        }
        if id == Self.lfm {
            return String(localized: "Organizations with $10 million or more in yearly revenue may not use it commercially. Below that, commercial use is allowed. Downloading it means you accept the license.")
        }
        return String(localized: "This license limits how the model may be used. Read it first.")
    }
}
