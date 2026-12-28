import CryptoKit
import Foundation

/// AWS Signature Version 4, for DynamoDB, S3 and servers that speak like S3. The secret itself is never sent.
struct AWSSignature {
    var key: String, secret: String, token: String?, region: String, service: String

    /// The headers to add. `headers` are signed along and must be sent as they are; `path` and `query` are already encoded, the query in the order of its names.
    func sign(_ method: String, path: String = "/", query: String = "", host: String, headers: [String: String] = [:], body: Data = Data(), at date: Date) -> [String: String] {
        let stamp = date.formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)Z",
                                             locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: Calendar(identifier: .gregorian)))
        let day = String(stamp.prefix(8)), scope = "\(day)/\(region)/\(service)/aws4_request", content = hex(SHA256.hash(data: body))
        var made = headers.merging(["host": host, "x-amz-date": stamp]) { $1 }
        made["x-amz-security-token"] = token
        if service == "s3" { made["x-amz-content-sha256"] = content }
        let sorted = made.sorted { $0.key < $1.key }, names = sorted.map(\.key).joined(separator: ";")
        let asked = "\(method)\n\(path)\n\(query)\n" + sorted.map { "\($0.key):\($0.value)\n" }.joined() + "\n\(names)\n\(content)"
        let toSign = "AWS4-HMAC-SHA256\n\(stamp)\n\(scope)\n\(hex(SHA256.hash(data: Data(asked.utf8))))"
        let signing = mac(mac(mac(mac(Data("AWS4\(secret)".utf8), day), region), service), "aws4_request")
        made["host"] = nil
        made["authorization"] = "AWS4-HMAC-SHA256 Credential=\(key)/\(scope), SignedHeaders=\(names), Signature=\(hex(mac(signing, toSign)))"
        return made
    }
    private func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
    private func mac(_ key: some ContiguousBytes, _ text: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key))) }
}
