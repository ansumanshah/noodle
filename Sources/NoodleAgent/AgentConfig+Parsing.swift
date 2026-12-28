import Foundation

extension AgentRunConfig {
    /// 10/8, 172.16/12, 192.168/16 or 127/8, written as a dotted IPv4 literal.
    static func isPrivateIPv4(_ host: String) -> Bool {
        let o = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard o.count == 4, host.split(separator: ".", omittingEmptySubsequences: false).count == 4 else { return false }
        return o[0] == 10 || o[0] == 127 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168)
    }
}

/// Parses `20m`, `90s`, `1h` or plain seconds.
public func parseDuration(_ s: String) -> Int? {
    guard let last = s.last else { return nil }
    let mult: Int
    var digits = s
    switch last {
    case "s": mult = 1; digits.removeLast()
    case "m": mult = 60; digits.removeLast()
    case "h": mult = 3600; digits.removeLast()
    default: mult = 1
    }
    guard let n = Int(digits), n > 0 else { return nil }
    return n * mult
}

/// Parses `2g`, `2048m` or plain MiB.
public func parseMemoryMiB(_ s: String) -> Int? {
    let lower = s.lowercased()
    if lower.hasSuffix("g"), let n = Double(lower.dropLast()) { return Int(n * 1024) }
    if lower.hasSuffix("m"), let n = Int(lower.dropLast()) { return n }
    return Int(lower)
}
