import Foundation
import NoodleCore
import Security

/// A link password from `--auth VALUE`, `--password` (generated) or `--password-stdin`.
struct LinkSecret {
    var password: String
    var user: String?
    var generated = false
}

/// Removes `--auth VALUE` from args and returns VALUE.
func takeLinkAuth(_ args: inout [String]) throws -> String? {
    guard let i = args.firstIndex(of: "--auth") else { return nil }
    guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else { throw CLIError.usage("--auth needs a passcode or user:pass (or - to read one line from stdin)") }
    let value = args[i + 1]
    args.removeSubrange(i...(i + 1))
    if args.contains("--auth") { throw CLIError.usage("give --auth once") }
    if value != "-" { err("Note: a password on the command line shows in the process list and shell history. Use --auth - to type it on stdin.") }
    return value
}

/// `--auth user:pass` splits at the first colon; anything else is a passcode. `--auth -` reads the value from stdin,
/// which keeps it out of the process list.
func linkSecret(auth: String?, args: [String]) throws -> LinkSecret? {
    let modes = [auth != nil, args.contains("--password"), args.contains("--password-stdin")].filter { $0 }.count
    guard modes <= 1 else { throw CLIError.usage("use one of --auth, --password or --password-stdin") }
    func checked(_ password: String, _ flag: String) throws -> String {
        guard (8...256).contains(password.utf8.count) else { throw CLIError.usage("\(flag) needs a password of 8 to 256 characters") }
        return password
    }
    if args.contains("--password") { return LinkSecret(password: generatePassphrase(), generated: true) }
    if args.contains("--password-stdin") {
        return LinkSecret(password: try checked(readLine(strippingNewline: true) ?? "", "--password-stdin"))
    }
    guard var value = auth else { return nil }
    if value == "-" { value = readLine(strippingNewline: true) ?? "" }
    if let colon = value.firstIndex(of: ":"), colon != value.startIndex {
        return LinkSecret(password: try checked(String(value[value.index(after: colon)...]), "--auth"), user: String(value[..<colon]))
    }
    return LinkSecret(password: try checked(value, "--auth"))
}

func printLinkSecret(_ secret: LinkSecret?) {
    guard let secret else { return }
    if secret.generated { out("Password: \(secret.password)  (shown once; it cannot be recovered)") }
    if let user = secret.user { out("Visitors sign in as \(user). Scripts can send it as HTTP Basic auth (curl -u).") }
}

/// `noodle link auth ID (--auth VALUE | --password | --password-stdin | --off)`: same URL, old sessions end.
func linkAuth(_ args: [String]) throws {
    var rest = Array(args.dropFirst())
    let auth = try takeLinkAuth(&rest)
    let ids = rest.filter { !$0.hasPrefix("--") }
    guard ids.count == 1, UUID(uuidString: ids[0]) != nil, rest.count == Set(rest).count,
          rest.allSatisfy({ ["--off", "--password", "--password-stdin", "--json"].contains($0) || $0 == ids[0] }) else {
        throw CLIError.usage(linkUsage)
    }
    let secret = try linkSecret(auth: auth, args: rest)
    let off = rest.contains("--off")
    guard off != (secret != nil) else { throw CLIError.usage("use --off, or one of --auth, --password or --password-stdin") }
    var body: [String: Any] = ["id": ids[0]]
    if let secret { body["password"] = secret.password; body["user"] = secret.user }
    let data = try linkRequest("POST", "/noodle/links/auth", body)
    if rest.contains("--json") {
        var object = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if let secret, secret.generated { object["password"] = secret.password }
        FileHandle.standardOutput.write(((try? JSONSerialization.data(withJSONObject: object)) ?? data) + Data([10])); return
    }
    out(off ? "Password removed. Anyone with the URL can connect again." : "Password set. The URL is unchanged and earlier sign-ins have ended.")
    printLinkSecret(secret)
}

/// 25 characters from a 32-letter alphabet, in groups of five: 125 bits from the system generator.
private func generatePassphrase() -> String {
    let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789K")
    var bytes = [UInt8](repeating: 0, count: 25)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { die("cannot read random bytes") }
    let chars = bytes.map { String(alphabet[Int($0) & 31]) }
    return stride(from: 0, to: 25, by: 5).map { chars[$0..<$0 + 5].joined() }.joined(separator: "-")
}
