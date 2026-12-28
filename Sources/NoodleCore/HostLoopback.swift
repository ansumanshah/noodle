import Foundation

/// The Mac loopback relay contract and its policy (docs/architecture/protocol.md "Port 1034").
/// Pure: parsing and target choice only, so the hostile cases are unit tested without a VM.
public enum HostLoopback {
    /// Host listens, main VM only. The agent dials it once per relayed container connection.
    public static let vsockPort: UInt32 = 1034
    /// Control op that starts the guest side.
    public static let guestOp = "host_loopback"
    public static let headerSize = 12
    /// Open relays at once, per side. One more is closed without a byte.
    public static let maxRelays = 64
    /// The model server's default port. Always treated as Noodle's own.
    public static let modelServerPort: UInt16 = 11345

    /// Where `model-runner.docker.internal` points in containers. Nobody has this address (RFC 5737): the guest hands
    /// connections to it to the relay, and the relay takes them to the Model Runner API and nowhere else.
    public static let modelsAddress = "192.0.2.80"
    public static let modelsName = "model-runner.docker.internal"
    /// Docker Desktop answers on 80, Docker's Linux package on 12434.
    public static let modelsPorts: Set<UInt16> = [80, 12434]

    public struct Request: Equatable, Sendable {
        public let port: UInt16
        /// The IPv4 address the container dialled, in network byte order: the Mac's end of the NAT link.
        public let gateway: UInt32
        /// The address the connection came from, as the VM's kernel saw it, in network byte order.
        public let source: UInt32
        public init(port: UInt16, gateway: UInt32, source: UInt32 = 0) { self.port = port; self.gateway = gateway; self.source = source }

        public var dialsModels: Bool { HostLoopback.text(gateway) == HostLoopback.modelsAddress }
        public var caller: String { HostLoopback.text(source) }
    }

    static func text(_ address: UInt32) -> String {
        withUnsafeBytes(of: address) { $0.map(String.init).joined(separator: ".") }
    }

    /// The header is data from the guest: anything other than version 2, family 4 and a nonzero port is refused.
    public static func parse(_ bytes: [UInt8]) -> Request? {
        guard bytes.count == headerSize, bytes[0] == 2, bytes[1] == 4 else { return nil }
        let port = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        guard port != 0 else { return nil }
        let gateway = bytes[4...7].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let source = bytes[8...11].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        return Request(port: port, gateway: gateway, source: source)
    }

    public static func header(_ r: Request) -> [UInt8] {
        var out: [UInt8] = [2, 4, UInt8(r.port >> 8), UInt8(r.port & 0xff)]
        withUnsafeBytes(of: r.gateway) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: r.source) { out.append(contentsOf: $0) }
        return out
    }

    public enum Target: Equatable, Sendable {
        case loopback4
        case loopback6
        /// The header address, network byte order.
        case gateway(UInt32)
    }

    /// Where the host connects, in order. A Noodle-owned port keeps only the NAT path it had before the relay existed,
    /// and the NAT path is offered only when the header names a Mac VM bridge address.
    public static func targets(for r: Request, noodleOwned: Bool, gatewayIsMacBridge: Bool) -> [Target] {
        var out: [Target] = noodleOwned ? [] : [.loopback4, .loopback6]
        if gatewayIsMacBridge { out.append(.gateway(r.gateway)) }
        return out
    }

    /// The model server's recorded port, `models/session.json` key `port`, when a session exists.
    public static func modelSessionPort(root: URL) -> UInt16? { port(in: "session.json", root: root) }

    /// The Model Runner API's port, `models/docker-access.json` key `port`, once something asked for it.
    public static func modelRunnerPort(root: URL) -> UInt16? { port(in: "docker-access.json", root: root) }

    private static func port(in name: String, root: URL) -> UInt16? {
        let file = root.appendingPathComponent("models", isDirectory: true).appendingPathComponent(name)
        guard let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let port = object["port"] as? Int, let value = UInt16(exactly: port), value != 0 else { return nil }
        return value
    }
}
