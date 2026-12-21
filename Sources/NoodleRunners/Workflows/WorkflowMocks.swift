import Foundation
import NoodleCore

/// What stands in for the outside world when a workflow runs on this Mac: fake secrets, variables and inputs, steps
/// that are skipped or replaced, and stand-in images for service containers. Read from `.noodle/mocks/<workflow>.yml`.
public struct WorkflowMocks: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        /// A step id, name, or the action it uses.
        public var match: String
        public var skip = false
        /// Why the step is skipped or replaced, shown in the run output.
        public var why: String?
        /// A shell script run instead of the step.
        public var run: String?
        /// Outputs the stand-in step sets, as if the real one had.
        public var outputs: [String: String] = [:]
        /// Exit status of the stand-in, 0 unless set.
        public var exit: Int?

        public init(match: String, skip: Bool = false, why: String? = nil, run: String? = nil, outputs: [String: String] = [:], exit: Int? = nil) {
            self.match = match; self.skip = skip; self.why = why; self.run = run; self.outputs = outputs; self.exit = exit
        }
    }

    public var event: String?
    public var secrets: [String: String] = [:]
    public var vars: [String: String] = [:]
    public var inputs: [String: String] = [:]
    public var steps: [Step] = []
    /// Service name to the image that stands in for it.
    public var services: [String: String] = [:]

    public init() {}

    public struct ParseError: Error, LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
    }

    public static func parse(_ yaml: String) throws(ParseError) -> WorkflowMocks {
        let doc: [String: Any]
        do { doc = try KubeYAML.parse(yaml).first ?? [:] } catch { throw ParseError(message: "the mock file is not valid YAML: \(error)") }
        func strings(_ key: String) throws(ParseError) -> [String: String] {
            guard let value = doc[key], !isEmpty(value) else { return [:] }
            guard let map = value as? [String: Any] else { throw ParseError(message: "\(key) must list NAME: value lines") }
            return map.mapValues { $0 as? String ?? "" }
        }
        var mocks = WorkflowMocks()
        mocks.event = doc["event"] as? String
        mocks.secrets = try strings("secrets")
        mocks.vars = try strings("vars")
        mocks.inputs = try strings("inputs")
        mocks.services = try strings("services")
        var list: [Any] = []
        if let value = doc["steps"], !isEmpty(value) {
            guard let items = value as? [Any] else { throw ParseError(message: "steps must be a list") }
            list = items
        }
        for (n, item) in list.enumerated() {
            guard let map = item as? [String: Any], let match = map["match"] as? String, !match.isEmpty else {
                throw ParseError(message: "steps item \(n + 1) needs match: with a step id, name or action")
            }
            var step = Step(match: match, skip: (map["skip"] as? String)?.lowercased() == "true", why: map["why"] as? String, run: map["run"] as? String)
            if let outputs = map["outputs"] {
                guard let o = outputs as? [String: Any] else { throw ParseError(message: "outputs of \(match) must list NAME: value lines") }
                step.outputs = o.mapValues { $0 as? String ?? "" }
            }
            // A newline would end the stand-in's `run: |` block and let the next line act as a workflow key.
            if (step.why?.contains(where: \.isNewline) ?? false) || step.outputs.contains(where: { $0.key.contains(where: \.isNewline) || $0.value.contains(where: \.isNewline) }) {
                throw ParseError(message: "why and outputs of \(match) must each fit on one line")
            }
            if let exit = map["exit"] as? String {
                guard let code = Int(exit), (0...255).contains(code) else { throw ParseError(message: "exit of \(match) must be 0 to 255") }
                step.exit = code
            }
            if step.skip, step.run != nil || !step.outputs.isEmpty {
                throw ParseError(message: "\(match) is both skipped and replaced; keep one")
            }
            mocks.steps.append(step)
        }
        return mocks
    }

    /// `key:` with nothing after it, or an empty flow collection the parser left as text.
    static func isEmpty(_ value: Any) -> Bool { (value as? String).map { ["", "{}", "[]"].contains($0) } ?? false }

    /// Where a workflow's mock file lives in its repo.
    /// Keeps the extension, so `ci.yml` and `ci.yaml` never share one file.
    public static func path(forWorkflow file: String) -> String { ".noodle/mocks/" + (file as NSString).lastPathComponent }
}
