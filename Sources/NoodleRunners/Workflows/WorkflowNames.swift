import Foundation
import NoodleCore

/// The secrets, variables and inputs a workflow reads, so every one has a fake value before a local run starts.
public struct WorkflowNames: Equatable, Sendable {
    public var secrets: [String] = []
    public var vars: [String] = []
    public var inputs: [String] = []

    public init(secrets: [String] = [], vars: [String] = [], inputs: [String] = []) {
        self.secrets = secrets; self.vars = vars; self.inputs = inputs
    }

    /// Names after `secrets.`, `vars.`, `inputs.` and `github.event.inputs.`, plus inputs the triggers declare.
    /// shortcut: a text scan, so `secrets[format(...)]` lookups are missed; they show up as empty values in the run.
    public static func find(yaml: String) -> WorkflowNames {
        var names = WorkflowNames()
        names.secrets = scan(yaml, after: "secrets.")
        names.vars = scan(yaml, after: "vars.")
        var inputs = Set(scan(yaml, after: "inputs."))
        if let doc = (try? KubeYAML.parse(yaml))?.first, let on = doc["on"] as? [String: Any] {
            for trigger in ["workflow_dispatch", "workflow_call"] {
                if let declared = (on[trigger] as? [String: Any])?["inputs"] as? [String: Any] { inputs.formUnion(declared.keys) }
            }
            if let declared = (on["workflow_call"] as? [String: Any])?["secrets"] as? [String: Any] {
                names.secrets = Array(Set(names.secrets).union(declared.keys)).sorted()
            }
        }
        names.inputs = inputs.sorted()
        return names
    }

    static func scan(_ text: String, after prefix: String) -> [String] {
        var found = Set<String>()
        var rest = Substring(text)
        while let range = rest.range(of: prefix) {
            // `my_secrets.x` or `github.event.inputs.x`: only the latter counts, by checking what comes before.
            let before = rest[..<range.lowerBound].last
            let name = rest[range.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
            if !name.isEmpty, before.map({ !($0.isLetter || $0.isNumber || $0 == "_") }) ?? true { found.insert(String(name)) }
            rest = rest[range.upperBound...]
        }
        return found.sorted()
    }

    /// Names the workflow reads that the mock file leaves out, as `secrets.X` lines, empty when all are there.
    public func missing(in mocks: WorkflowMocks) -> [String] {
        secrets.filter { mocks.secrets[$0] == nil }.map { "secrets." + $0 }
            + vars.filter { mocks.vars[$0] == nil }.map { "vars." + $0 }
            + inputs.filter { mocks.inputs[$0] == nil }.map { "inputs." + $0 }
    }
}
