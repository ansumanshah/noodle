import Foundation
import Network
import NoodleCore
import Security

/// TLS in front of the model server for other devices. Lives in the supervisor process, so it exists only while a server
/// runs with network access on. It relays bytes both ways, except the phone chat page (`ModelPhonePage`), which it answers itself: the server's own key check decides
/// everything else.
/// Nothing runs while idle: no timers, no polling; a timer exists only during one connection's handshake.
final class ModelHTTPSRelay: @unchecked Sendable {
    private let maxConnections: Int
    private let handshakeSeconds: Double
    private let queue = DispatchQueue(label: "noodle.model.https-relay")
    private let listener: NWListener
    private let upstream: @Sendable () -> NWEndpoint?
    private var live: [ObjectIdentifier: Pair] = [:]  // queue-confined
    private let started = DispatchSemaphore(value: 0)
    private var failure: String?  // set before `started` is signalled

    /// One client and its server connection. Each direction ends with its own end-of-stream.
    private final class Pair: @unchecked Sendable {
        let client: NWConnection, server: NWConnection
        var open = 2, clientReady = false, serverReady = false
        var limit: DispatchWorkItem?
        init(client: NWConnection, server: NWConnection) { self.client = client; self.server = server }
    }

    /// `upstream` is chosen per connection. `loopbackOnly` is for tests; production listens on every interface.
    init(identity: SecIdentity, port: UInt16, loopbackOnly: Bool = false, maxConnections: Int = 64, handshakeSeconds: Double = 10,
         upstream: @escaping @Sendable () -> NWEndpoint?) throws {
        let options = NWProtocolTLS.Options()
        guard let secIdentity = sec_identity_create(identity) else { throw CLIError("the HTTPS certificate could not be used") }
        sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_local_identity(options.securityProtocolOptions, secIdentity)
        sec_protocol_options_add_tls_application_protocol(options.securityProtocolOptions, "http/1.1")
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 60
        let parameters = NWParameters(tls: options, tcp: tcp)
        // The model server binds 0.0.0.0 only; an IPv6 listener would accept connections for nothing.
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw CLIError("invalid HTTPS port \(port)") }
        if loopbackOnly { parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort) }
        listener = loopbackOnly ? try NWListener(using: parameters) : try NWListener(using: parameters, on: nwPort)
        self.upstream = upstream
        self.maxConnections = maxConnections
        self.handshakeSeconds = handshakeSeconds
    }

    /// Imports the PKCS#12 from `ModelLANCA.identityBundle` in memory; the keychain is not touched.
    static func identity(bundle: Data) throws -> SecIdentity {
        var items: CFArray?
        let status = SecPKCS12Import(bundle as CFData, [kSecImportExportPassphrase: LocalCA.bundlePassphrase,
                                                        kSecImportToMemoryOnly: true] as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first,
              let any = first[kSecImportItemIdentity as String] else { throw CLIError("the HTTPS certificate could not be loaded (\(status))") }
        return any as! SecIdentity // swiftlint:disable:this force_cast
    }

    /// Returns the port once the listener accepts connections.
    func start() throws -> UInt16 {
        listener.stateUpdateHandler = { [self] state in
            switch state {
            case .ready: started.signal()
            case .failed(let error): failure = "\(error)"; started.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [self] connection in accept(connection) }
        listener.start(queue: queue)
        guard started.wait(timeout: .now() + 5) == .success else { listener.cancel(); throw CLIError("the HTTPS listener did not start") }
        if let failure { listener.cancel(); throw CLIError("the HTTPS listener could not start (\(failure))") }
        return listener.port?.rawValue ?? 0
    }

    /// Closes the port and every open connection.
    func stop() {
        listener.cancel()
        queue.sync { for pair in live.values { pair.client.cancel(); pair.server.cancel() }; live.removeAll() }
    }

    private func accept(_ client: NWConnection) {
        guard live.count < maxConnections, let target = upstream() else { return client.cancel() }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // The key travels on this hop. Over the Mac's own loopback interface no system proxy can see it, and nothing falls back to one.
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.preferNoProxies = true
        parameters.requiredInterfaceType = .loopback
        let pair = Pair(client: client, server: NWConnection(to: target, using: parameters))
        live[ObjectIdentifier(pair)] = pair
        pair.limit = DispatchWorkItem { [self] in close(pair, force: true) }
        queue.asyncAfter(deadline: .now() + handshakeSeconds, execute: pair.limit!)
        pair.server.stateUpdateHandler = { [self] state in
            switch state {
            case .ready: pair.serverReady = true; begin(pair)
            case .failed, .waiting: close(pair)
            default: break
            }
        }
        client.stateUpdateHandler = { [self] state in
            switch state {
            case .ready: pair.clientReady = true; begin(pair)
            case .failed, .waiting, .cancelled: close(pair)
            default: break
            }
        }
        pair.server.start(queue: queue)
        client.start(queue: queue)
    }

    private func begin(_ pair: Pair) {
        guard pair.clientReady, pair.serverReady else { return }
        pump(pair, from: pair.client, to: pair.server)
        pump(pair, from: pair.server, to: pair.client)
    }

    /// `force` skips the graceful TLS shutdown, which would wait on a peer that never finished its handshake.
    private func close(_ pair: Pair, force: Bool = false) {
        pair.limit?.cancel()
        if force { pair.client.forceCancel(); pair.server.forceCancel() } else { pair.client.cancel(); pair.server.cancel() }
        // The handlers hold the pair and the pair holds the connections; drop both so the sockets are released.
        pair.client.stateUpdateHandler = nil; pair.server.stateUpdateHandler = nil; pair.limit = nil
        live[ObjectIdentifier(pair)] = nil
    }

    /// Forwards one direction a chunk at a time: the next read waits for the write, so a slow reader slows the sender.
    /// A request for the phone chat page is answered from here and ends the connection; the server never sees it. Browsers reuse
    /// connections, so it can follow other requests.
    private func pump(_ pair: Pair, from: NWConnection, to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, ended, error in
            guard error == nil else { return close(pair) }
            // The handshake bound holds until the client has sent something, so silent connections cannot keep their slots.
            if from === pair.client, let data, !data.isEmpty { pair.limit?.cancel(); pair.limit = nil }
            if from === pair.client, let data, ModelPhonePage.wants(data) {
                return from.send(content: ModelPhonePage.response, contentContext: .finalMessage, isComplete: true,
                                 completion: .contentProcessed { _ in self.close(pair) })
            }
            let next = { [self] in
                guard ended else { return pump(pair, from: from, to: to) }
                // The server finished its response: tell the client, then close. A client that finished sending first is a
                // half-close: the server may still be streaming, so only that direction ends.
                let responseDone = from === pair.server
                to.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in if responseDone { self.close(pair) } })
                pair.open -= 1
                if pair.open == 0 { close(pair) }
            }
            guard let data, !data.isEmpty else { return next() }
            to.send(content: data, completion: .contentProcessed { error in error == nil ? next() : self.close(pair) })
        }
    }
}
