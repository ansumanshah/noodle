import Foundation
import NoodleCore

/// Web page reads shared by the app's chat and `noodle mcp`: fetch with limits and a private-address guard, then a
/// small readability pass over the HTML. The app adds pasteboard links and chat documents in an extension.
public enum ModelWebPage {
    public static let maximumDownload = 5_000_000
    public static let maximumToolDownload = 500_000
    public static let timeout: TimeInterval = 15

    /// Loopback, link-local, private-range and `.local` hosts, by name or literal address.
    public static func isPrivate(host: String) -> Bool {
        var host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }  // "localhost." is the same name
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".internal") { return true }
        if host.contains(":") {
            // Parse so "0:0:0:0:0:0:0:1" matches ::1; an address that does not parse is refused.
            var address = in6_addr()
            guard inet_pton(AF_INET6, host, &address) == 1 else { return true }
            let b = withUnsafeBytes(of: &address) { Array($0) }
            let zeros = b[0..<10].allSatisfy { $0 == 0 }
            return (zeros && b[10] == 0 && b[11] == 0 && b[12..<15].allSatisfy { $0 == 0 } && b[15] <= 1)
                || (b[0] & 0xfe) == 0xfc || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) || (zeros && b[10] == 0xff && b[11] == 0xff)
        }
        let p = host.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || p[0] == 127 || p[0] == 0 || (p[0] == 169 && p[1] == 254) || (p[0] == 172 && (16...31).contains(p[1]))
            || (p[0] == 192 && p[1] == 168) || (p[0] == 100 && (64...127).contains(p[1]))
    }

    /// True when any address the name resolves to is private. Blocking, so it runs off the caller's thread. The connection resolves again, so `refuses` checks the address it actually used.
    public static func resolvesToPrivate(_ host: String) async -> Bool {
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                var hints = addrinfo(); hints.ai_socktype = SOCK_STREAM
                var list: UnsafeMutablePointer<addrinfo>?
                // A failed lookup is not called private (offline, a typo, a name only the proxy knows): `refuses` still
                // checks the address the connection really reached.
                guard getaddrinfo(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), nil, &hints, &list) == 0 else { return done.resume(returning: false) }
                defer { freeaddrinfo(list) }
                var next = list
                while let info = next?.pointee {
                    var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let resolved = getnameinfo(info.ai_addr, info.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST)
                    if resolved == 0, isPrivate(host: String(cBuffer: name)) { return done.resume(returning: true) }
                    next = info.ai_next
                }
                done.resume(returning: false)
            }
        }
    }

    /// Whether the addresses the connections reached (redirects included) void the page. The request itself still reaches the address; only the content is withheld.
    /// A link typed as a private host stays allowed for the user, never for the model.
    public static func refuses(remotes: [String], host: String, forModel: Bool) -> Bool {
        // No address (a proxy, a cached response) means nothing was reached directly, so the page stays readable; the name check already ran.
        (forModel || !isPrivate(host: host)) && remotes.contains { isPrivate(host: $0) }
    }

    /// Collects the body in chunks, stops at the size cap, and refuses redirects to private addresses (by name or by DNS answer). The link the user typed may itself be a private one.
    private final class Loader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let maximum: Int, httpsOnly: Bool
        var data = Data(), response: HTTPURLResponse?, tooBig = false, blocked = false, remotes: [String] = []
        var finish: ((Error?) -> Void)?

        init(maximum: Int, httpsOnly: Bool) { self.maximum = maximum; self.httpsOnly = httpsOnly }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            let scheme = request.url?.scheme?.lowercased()
            guard let url = request.url, httpsOnly ? scheme == "https" : ["http", "https"].contains(scheme),
                  let host = url.host, !isPrivate(host: host), !(await resolvesToPrivate(host)) else {
                blocked = true
                return nil
            }
            return request
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
            self.response = response as? HTTPURLResponse
            return .allow
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            data.append(chunk)
            if data.count > maximum { tooBig = true; dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            remotes += metrics.transactionMetrics.compactMap(\.remoteAddress)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { finish?(error) }
    }

    /// The page body and whether it is plain text rather than HTML. `forModel` is a model's tool call: https only,
    /// no private host even when typed, and a smaller cap.
    /// `images` also accepts a png, jpeg, gif or webp body; `image` is then its MIME type.
    public static func fetch(_ url: URL, forModel: Bool = false, images: Bool = false) async throws -> (data: Data, plain: Bool, image: String?) {
        let host = url.host ?? String(localized: "That page")
        let maximum = forModel ? maximumToolDownload : maximumDownload
        if forModel, url.scheme?.lowercased() != "https" { throw ModelToolError(String(localized: "Only https web pages can be read.")) }
        // A public name that resolves to a private address is refused; a link typed as a private host is the user's choice
        // (the model's is not).
        if let name = url.host, forModel || !isPrivate(host: name) {
            var blocked = isPrivate(host: name)
            if !blocked { blocked = await resolvesToPrivate(name) }
            if blocked { throw ModelToolError(String(localized: "\(host) points to a private address, so it wasn’t opened.")) }
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(images ? "text/html,text/plain;q=0.9,image/*;q=0.8" : "text/html,text/plain;q=0.9", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 30
        ProxyResolver.apply(to: configuration, host: url.host)
        let loader = Loader(maximum: maximum, httpsOnly: forModel)
        let session = URLSession(configuration: configuration, delegate: loader, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let failed: Error? = await withCheckedContinuation { done in
            loader.finish = { done.resume(returning: $0) }
            session.dataTask(with: request).resume()
        }
        if loader.blocked { throw ModelToolError(String(localized: "\(host) sent Noodle to a private address, so it wasn’t opened.")) }
        if refuses(remotes: loader.remotes, host: url.host ?? "", forModel: forModel) {
            throw ModelToolError(String(localized: "\(host) points to a private address, so it wasn’t opened."))
        }
        if loader.tooBig {
            let size = ByteCountFormatter.string(fromByteCount: Int64(maximum), countStyle: .file)
            throw ModelToolError(String(localized: "\(host) is too large to read (over \(size))."))
        }
        guard let http = loader.response, failed == nil else {
            throw ModelToolError(String(localized: "\(host) couldn’t be reached. Check the link and your connection."))
        }
        guard (200..<300).contains(http.statusCode) else { throw ModelToolError(String(localized: "\(host) didn’t return the page (error \(http.statusCode)).")) }
        let kind = (http.value(forHTTPHeaderField: "Content-Type") ?? "text/html").lowercased()
        if images, let mime = ModelToolFiles.imageTypes.values.first(where: { kind.hasPrefix($0) }) { return (loader.data, false, mime) }
        guard kind.contains("html") || kind.hasPrefix("text/plain") else { throw ModelToolError(String(localized: "\(host) isn’t a web page, so it can’t be read.")) }
        return (loader.data, kind.hasPrefix("text/plain"), nil)
    }

    // MARK: Readability

    /// Title and main text as Markdown-ish plain text. Shortcut: regex scanning, so nested same-name blocks (a nav inside a nav) can leak a little text.
    public static func read(_ html: String) -> (title: String?, body: String) {
        var page = replace(html, "<!--.*?-->", "")
        let title = firstMatch(page, "<title[^>]*>(.*?)</title>").map(clean).flatMap { $0.isEmpty ? nil : $0 }
        for tag in ["script", "style", "noscript", "template", "svg", "form", "nav", "aside", "iframe", "button", "select"] {
            page = replace(page, "<\(tag)\\b[^>]*>.*?</\(tag)>", "")
        }
        var region = largest(page, "article") ?? largest(page, "main")
        if region == nil {
            var body = firstMatch(page, "<body[^>]*>(.*)</body>", raw: true) ?? page
            for tag in ["header", "footer"] { body = replace(body, "<\(tag)\\b[^>]*>.*?</\(tag)>", "") }
            region = body
        }
        return (title, markdown(region ?? page))
    }

    /// From the first opening tag to the last closing tag of that name.
    private static func largest(_ html: String, _ tag: String) -> String? {
        firstMatch(html, "<\(tag)\\b[^>]*>(.*)</\(tag)>", raw: true)
    }

    private static func markdown(_ html: String) -> String {
        var blocks: [String] = []
        // The sentinel is ours alone: a page's own \u{1} or &#1; must not forge a placeholder.
        var s = html.replacingOccurrences(of: "\u{1}", with: "")
        // Code blocks first: their whitespace is kept.
        s = transform(s, "<pre\\b[^>]*>(.*?)</pre>") { m in
            blocks.append("\n\n```\n" + decode(strip(m[1])).trimmingCharacters(in: .newlines) + "\n```\n\n")
            return "\u{1}\(blocks.count - 1)\u{1}"
        }
        s = transform(s, "<h([1-6])\\b[^>]*>(.*?)</h\\1>") { m in "\n\n" + String(repeating: "#", count: Int(m[1]) ?? 1) + " " + strip(m[2]) + "\n\n" }
        s = replace(s, "<li\\b[^>]*>", "\n- ")
        s = replace(s, "<code\\b[^>]*>(.*?)</code>", "`$1`")
        s = replace(s, "</?(p|div|ul|ol|blockquote|table|tr|section|figure|figcaption|dd|dt|dl)\\b[^>]*>|<br\\s*/?>", "\n")
        s = decode(strip(s))
        s = s.components(separatedBy: "\n").map { replace($0, "[ \\t\u{a0}]+", " ").trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        s = replace(s, "\n{3,}", "\n\n")
        for (i, block) in blocks.enumerated() { s = s.replacingOccurrences(of: "\u{1}\(i)\u{1}", with: block) }
        return replace(s, "\n{3,}", "\n\n")
    }

    private static func strip(_ s: String) -> String { replace(s, "<[^>]*>", "") }
    private static func clean(_ s: String) -> String { replace(decode(strip(s)), "\\s+", " ").trimmingCharacters(in: .whitespaces) }

    private static let entities = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "mdash": "—", "ndash": "–",
        "hellip": "…", "rsquo": "’", "lsquo": "‘", "ldquo": "“", "rdquo": "”", "copy": "©",
    ]

    public static func decode(_ s: String) -> String {
        transform(s, "&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);") { m in
            let name = m[1]
            if name.hasPrefix("#x") { return UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { $0.value == 1 ? "" : String($0) } ?? m[0] }
            if name.hasPrefix("#") { return UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { $0.value == 1 ? "" : String($0) } ?? m[0] }
            return entities[name] ?? m[0]
        }
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
        } catch {
            preconditionFailure("invalid web page pattern \(pattern)")
        }
    }

    private static func replace(_ s: String, _ pattern: String, _ template: String) -> String {
        regex(pattern).stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    private static func firstMatch(_ s: String, _ pattern: String, raw: Bool = false) -> String? {
        guard let m = regex(pattern).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// Replaces each match with the closure's result; `m` holds the whole match then its groups.
    private static func transform(_ s: String, _ pattern: String, _ body: ([String]) -> String) -> String {
        var out = "", last = s.startIndex
        for match in regex(pattern).matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let whole = Range(match.range, in: s) else { continue }
            let groups = (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
            out += s[last..<whole.lowerBound] + body(groups)
            last = whole.upperBound
        }
        return out + s[last...]
    }
}
