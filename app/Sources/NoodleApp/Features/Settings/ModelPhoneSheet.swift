import CoreImage.CIFilterBuiltins
import SwiftUI

/// The link behind the code: the model server's chat page over HTTPS, on the Wi-Fi or through Tailscale, with the key in the fragment, which browsers never send.
struct ModelPhoneLink: Equatable {
    let page: URL
    /// What the phone must trust first. Nil through Tailscale, whose certificate phones already trust.
    let certificate: URL?

    /// From `noodle model network --json`. Nil when HTTPS is off, for example while no model server runs.
    init?(network json: [String: Any], key: String) {
        guard key.count == 64, key.allSatisfy(\.isHexDigit), let base = (json["tailscaleBaseURL"] ?? json["httpsBaseURL"]) as? String, base.hasSuffix("/v1"),
              let page = URL(string: base.dropLast(2) + "chat#" + key) else { return nil }
        self.page = page
        if json["tailscaleBaseURL"] != nil { certificate = nil; return }
        guard let file = json["caCertificate"] as? String else { return nil }
        certificate = URL(fileURLWithPath: file)
    }

    /// `tailscale` turns sharing through Tailscale on or off first; nil keeps what is set, checking again that it works.
    static func current(tailscale: Bool?) async -> Result<ModelPhoneLink, ModelPhoneProblem> {
        if let tailscale {
            let set = await CLI.run(["model", "network", "tailscale", tailscale ? "on" : "off"], timeout: 150)
            guard set.code == 0 else {
                let reason = set.output.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(ModelPhoneProblem(note: reason.hasPrefix("noodle: ") ? String(reason.dropFirst(8)) : reason, tailscale: true))
            }
        }
        let info = await CLI.run(["model", "network", "--json"], timeout: 10)
        let key = await CLI.run(["model", "key"], timeout: 10).output.trimmingCharacters(in: .whitespacesAndNewlines)
        let json = (try? JSONSerialization.jsonObject(with: Data(info.output.utf8))) as? [String: Any] ?? [:]
        if tailscale == nil, json["tailscaleBaseURL"] != nil { return await current(tailscale: true) }
        if let link = ModelPhoneLink(network: json, key: key) { return .success(link) }
        return .failure(ModelPhoneProblem(note: (json["httpsNote"] as? String).map { String(localized: "The secure address is off: \($0).") }))
    }

    var code: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(page.absoluteString.utf8)
        guard let image = filter.outputImage?.samplingNearest().transformed(by: .init(scaleX: 10, y: 10)) else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }
}

/// `tailscale` is how the switch stands: on after sharing failed to start, so Try Again retries it, or failed to stop.
struct ModelPhoneProblem: Error, Equatable { var note: String?; var tailscale = false }

struct ModelPhoneSheet: View {
    let load: (_ tailscale: Bool?) async -> Result<ModelPhoneLink, ModelPhoneProblem>
    @State private var tailscale = false
    @State private var result: Result<ModelPhoneLink, ModelPhoneProblem>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: Space.panel) {
            Text("Chat on Your Phone").font(.title2.weight(.semibold))
            switch result {
            case .success(let link): ready(link)
            case .failure(let problem):
                Text(problem.note ?? String(localized: "Start a model on this Mac first, then try again."))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
                Button("Try Again") { Task { await reload(tailscale ? true : nil) } }
            case nil:
                ProgressView().controlSize(.small)
                if tailscale {
                    Text("Setting up Tailscale. The first time can take a minute.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle("Use Tailscale", isOn: Binding(get: { tailscale }, set: { on in
                tailscale = on
                Task { await reload(on) }
            }))
            .toggleStyle(.switch).disabled(result == nil)
            .help("Chat from anywhere, with Tailscale on this Mac and your phone")
            HStack { Spacer(); Button("Done") { dismiss() }.buttonStyle(.primaryAction).keyboardShortcut(.defaultAction) }
        }
        .padding(Space.xl)
        .frame(width: 380)
        // The sheet opens at the size of the spinner: without this the code shrinks and the text is cut to fit it.
        .fixedSize(horizontal: false, vertical: true)
        .task { await reload(nil) }
    }

    /// One load at a time: the switch and Try Again are gone or off while `result` is nil.
    private func reload(_ on: Bool?) async {
        result = nil
        let loaded = await load(on)
        switch loaded {
        case .success(let link): tailscale = link.certificate == nil
        case .failure(let problem): tailscale = problem.tailscale
        }
        result = loaded
    }

    @ViewBuilder private func ready(_ link: ModelPhoneLink) -> some View {
        Text(link.certificate == nil
             ? "With Tailscale on, point your phone's camera at this code. It works away from home too. The model runs on this Mac."
             : "On the same Wi-Fi, point your phone's camera at this code. The model runs on this Mac.")
            .foregroundStyle(.secondary).multilineTextAlignment(.center)
        if let code = link.code {
            Image(decorative: code, scale: 1).resizable().scaledToFit().frame(width: 220, height: 220)
                .padding(Space.m).background(.white, in: RoundedRectangle(cornerRadius: Radius.card))
                .accessibilityElement().accessibilityLabel("Code to scan with your phone")
        }
        VStack(alignment: .leading, spacing: Space.s) {
            if link.certificate != nil {
                Text("The first time, your phone does not know this Mac. Send it the certificate, install it, then scan.")
                Text("On iPhone: Settings, General, VPN & Device Management, then General, About, Certificate Trust Settings.")
            }
            Text("Anyone with this code can use your models until you make a new key.")
        }
        .font(.caption).foregroundStyle(.secondary)
        if let certificate = link.certificate { ShareLink("Send Certificate…", item: certificate) }
    }
}
