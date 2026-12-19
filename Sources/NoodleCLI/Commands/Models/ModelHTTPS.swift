import Foundation
import Network
import NoodleCore
import NoodleModels

/// The HTTPS network address of the model server: where it is printed, and how the supervisor starts it.
enum ModelHTTPS {
    static let trustSentence = "Install and trust this certificate authority file on the other device before using the HTTPS address."

    /// The extra fields `noodle model endpoint` and `noodle model network` add, in text and JSON.
    struct Info: Encodable, Equatable {
        var httpsBaseURL: String?
        var httpsBaseURLByAddress: String?
        var caCertificate: String?
        var httpsNote: String?
        var tailscaleBaseURL: String?

        var lines: [String] {
            if let httpsBaseURL {
                return ["HTTPS network base URL: \(httpsBaseURL)"]
                    + (httpsBaseURLByAddress.map { ["HTTPS network base URL (by address): \($0)"] } ?? [])
                    + (caCertificate.map { ["Certificate authority file: \($0)", ModelHTTPS.trustSentence] } ?? [])
                    + (tailscaleBaseURL.map { ["Tailscale base URL: \($0)"] } ?? [])
            }
            return httpsNote.map { ["HTTPS network address is off: \($0)"] } ?? []
        }
    }

    /// The supervisor's one-port-up rule: HTTPS listens next to the model port.
    static func port(forServer port: Int) -> Int { port + 1 }

    static func info(httpsPort: Int?, note: String?, host: String?, ip: String?, ca: URL) -> Info {
        guard let httpsPort, let host else { return Info(httpsNote: note) }
        return Info(httpsBaseURL: "https://\(host):\(httpsPort)/v1",
                    httpsBaseURLByAddress: ip.flatMap { ModelLANCA.isPrivateIPv4($0) ? $0 : nil }.map { "https://\($0):\(httpsPort)/v1" },
                    caCertificate: ca.path)
    }

    /// For a running server with network access on; nil when there is nothing to say.
    static func info(session: ModelRunner.Session?, root: URL) -> Info? {
        guard ModelNetworkSetting.enabled(root: root), let session else { return nil }
        // The name and address in the running certificate, not the Mac's current ones.
        let ca = ModelLANCA(root: root, host: session.httpsHost ?? "").certificate
        var info = info(httpsPort: session.httpsPort, note: session.httpsNote, host: session.httpsHost, ip: session.httpsAddress, ca: ca)
        info.tailscaleBaseURL = session.httpsPort.flatMap { ModelTailscale(root: root).baseURL(httpsPort: $0) }
        return info
    }

    /// Adds the HTTPS fields to a JSON object by encoding both into one container.
    struct Merged<Base: Encodable>: Encodable {
        let base: Base
        let https: Info?
        func encode(to encoder: Encoder) throws {
            try base.encode(to: encoder)
            try https?.encode(to: encoder)
        }
    }

    /// The model server as a device on the network sees it: this Mac's LAN address, never loopback.
    static func upstream(port: Int) -> NWEndpoint? {
        guard let ip = ModelNetworkAddress.lanIPv4().flatMap({ IPv4Address($0) }), let port = NWEndpoint.Port(rawValue: UInt16(port)) else { return nil }
        return .hostPort(host: .ipv4(ip), port: port)
    }

    /// Starts the relay for a server on `port`. The server is reached through this Mac's LAN address, never loopback, so it
    /// sees a non-loopback peer and applies exactly the key check a device on the network gets (the runtime exempts
    /// loopback from some routes, e.g. mlx-serve's `/v1/load-progress`, and llama-server's Host check only passes
    /// loopback names on a loopback connection). Returns the HTTPS port, or why it is off.
    ///
    /// HTTPS is set up once, here, at server start: a server started before the Mac has a name or address has none until restart.
    /// `ready` says the runtime we started is alive and answering; until then the relay refuses, so a stranger that takes the
    /// model port while the runtime is down never receives a key. `host` and `address` are what the certificate carries.
    static func start(serverPort: Int, root: URL, ready: @escaping @Sendable () -> Bool)
        -> (relay: ModelHTTPSRelay?, port: Int?, note: String?, host: String?, address: String?) {
        guard let name = ModelNetworkAddress.localHostName() else { return (nil, nil, "this Mac has no local host name", nil, nil) }
        guard ModelNetworkAddress.lanIPv4() != nil else { return (nil, nil, "this Mac has no network address", nil, nil) }
        let host = "\(name.lowercased()).local", httpsPort = port(forServer: serverPort)
        guard httpsPort <= 65535 else { return (nil, nil, "no port left next to the model port", nil, nil) }
        // Claimed before listening, like the model port: the Mac loopback relay must not give containers a path to it.
        NoodleOwnedPorts.shared.claim(httpsPort)
        do {
            let ca = ModelLANCA(root: root, host: host)
            let ip = ModelNetworkAddress.lanIPv4().flatMap { ModelLANCA.isPrivateIPv4($0) ? $0 : nil }
            let bundle = try ca.identityBundle(ip: ip)
            if bundle.newAuthority {
                err("A new HTTPS certificate authority was made for \(host). Trust \(ca.certificate.path) again on other devices.")
                ca.noticeShown()
            }
            let relay = try ModelHTTPSRelay(identity: ModelHTTPSRelay.identity(bundle: bundle.bundle), port: UInt16(httpsPort)) {
                ready() ? upstream(port: serverPort) : nil
            }
            _ = try relay.start()
            return (relay, httpsPort, nil, host, ip)
        } catch {
            NoodleOwnedPorts.shared.release(httpsPort)
            return (nil, nil, "\(error)", nil, nil)
        }
    }
}
