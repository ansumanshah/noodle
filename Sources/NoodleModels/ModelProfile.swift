import Foundation

public struct ModelProfileError: Error, LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
}

/// A named setup for one installed model: sampling, thinking and a system prompt.
/// The profile name is a plain id (`qwen-coding`, meant to work as a model name later), never `<model>:<profile>`: model ids already
/// contain `:` and `/` (`hf.co/org/repo:UD-IQ1_S`), so a name without either cannot be confused with one.
/// Context size is not part of a profile: it needs a server restart, so it stays a server setting.
public struct ModelProfile: Codable, Equatable, Sendable {
    public var name: String
    public var model: String
    public var temperature: Double?
    public var topP: Double?
    public var topK: Int?
    public var minP: Double?
    public var thinking: Bool?
    public var system: String?

    public init(name: String, model: String, temperature: Double? = nil, topP: Double? = nil, topK: Int? = nil,
                minP: Double? = nil, thinking: Bool? = nil, system: String? = nil) {
        self.name = name; self.model = model; self.temperature = temperature; self.topP = topP
        self.topK = topK; self.minP = minP; self.thinking = thinking; self.system = system
    }

    public static func validName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#, options: .regularExpression) != nil
    }

    func validate() throws {
        guard Self.validName(name) else {
            throw ModelProfileError(message: "profile names use letters, digits, '.', '_' and '-' (no ':' or '/')")
        }
        guard !model.isEmpty else { throw ModelProfileError(message: "a profile needs a model") }
        func bad(_ field: String) -> ModelProfileError { ModelProfileError(message: "invalid \(field)") }
        if let temperature, !(0...2).contains(temperature) { throw bad("temperature (0 to 2)") }
        if let topP, !(0...1).contains(topP) { throw bad("top-p (0 to 1)") }
        if let minP, !(0...1).contains(minP) { throw bad("min-p (0 to 1)") }
        if let topK, topK < 0 { throw bad("top-k") }
    }

    /// Fills fields the request leaves unset: explicit request field, then profile, then the model default.
    /// A request that names the profile is pointed at the profile's model. An existing system message wins over the profile's.
    public func apply(to body: [String: Any]) -> [String: Any] {
        var body = body
        if body["model"] as? String == name { body["model"] = model }
        func fill(_ key: String, _ value: Any?) { if body[key] == nil, let value { body[key] = value } }
        fill("temperature", temperature); fill("top_p", topP); fill("top_k", topK); fill("min_p", minP)
        if let thinking {
            var kwargs = body["chat_template_kwargs"] as? [String: Any] ?? [:]
            // The app and OpenAI-style clients spell the toggle differently; either one counts as explicit.
            if body["enable_thinking"] == nil, kwargs["enable_thinking"] == nil {
                body["enable_thinking"] = thinking
                kwargs["enable_thinking"] = thinking
                body["chat_template_kwargs"] = kwargs
            }
        }
        if let system, !system.isEmpty, var messages = body["messages"] as? [[String: Any]],
           !messages.contains(where: { $0["role"] as? String == "system" }) {
            messages.insert(["role": "system", "content": system], at: 0)
            body["messages"] = messages
        }
        return body
    }
}

/// Profiles live in `<root>/models/profiles.json`, shared by the CLI and the app.
public enum ModelProfiles {
    public static func file(root: URL) -> URL { root.appendingPathComponent("models/profiles.json") }

    public static func load(root: URL) -> [ModelProfile] {
        guard let data = try? Data(contentsOf: file(root: root)),
              let all = try? JSONDecoder().decode([ModelProfile].self, from: data) else { return [] }
        return all
    }

    /// `reserved` holds every installed and catalog model id, so a profile never shadows a real model.
    public static func add(_ profile: ModelProfile, reserved: Set<String>, root: URL) throws {
        try profile.validate()
        var all = load(root: root)
        guard !reserved.contains(profile.name), !all.contains(where: { $0.name == profile.name }) else {
            throw ModelProfileError(message: "the name \(profile.name) is already used by a model or a profile")
        }
        guard reserved.contains(profile.model) else {
            throw ModelProfileError(message: "model \(profile.model) is not installed or in the catalog")
        }
        all.append(profile)
        try save(all, root: root)
    }

    public static func remove(_ name: String, root: URL) throws {
        var all = load(root: root)
        guard all.contains(where: { $0.name == name }) else {
            throw ModelProfileError(message: "no profile named \(name)")
        }
        all.removeAll { $0.name == name }
        try save(all, root: root)
    }

    /// Nil when `name` is not a profile (a real model id, or unknown to Noodle).
    public static func resolve(_ name: String, in profiles: [ModelProfile]) -> ModelProfile? {
        profiles.first { $0.name == name }
    }

    private static func save(_ all: [ModelProfile], root: URL) throws {
        let target = file(root: root)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(all).write(to: target, options: .atomic)
    }
}
