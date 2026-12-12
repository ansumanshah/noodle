import Foundation
import NoodleCore
import NoodleModels

/// `noodle model profile add|list|rm`. Profiles apply in the app's chat; the API and `noodle model run` come later.
func cmdModelProfile(_ args: [String], store: ModelStore) throws {
    let root = paths.root
    switch args.first {
    case "list" where args.count <= 2:
        let profiles = ModelProfiles.load(root: root)
        if args.contains("--json") { out(jsonLine(encoding: profiles)); return }
        for p in profiles { out("\(p.name)\t\(p.model)") }
    case "rm" where args.count == 2:
        try ModelProfiles.remove(args[1], root: root)
        out("Removed profile \(args[1])")
    case "add" where args.count >= 2:
        var profile = ModelProfile(name: args[1], model: "")
        var rest = Array(args.dropFirst(2))[...]
        func value(_ flag: String) throws -> String {
            guard let v = rest.popFirst() else { throw CLIError.usage("\(flag) needs a value") }
            return v
        }
        func number(_ flag: String) throws -> Double {
            guard let n = Double(try value(flag)) else { throw CLIError.usage("\(flag) needs a number") }
            return n
        }
        while let flag = rest.popFirst() {
            switch flag {
            case "--model": profile.model = try value(flag)
            case "--temperature": profile.temperature = try number(flag)
            case "--top-p": profile.topP = try number(flag)
            case "--min-p": profile.minP = try number(flag)
            case "--top-k":
                guard let k = Int(try value(flag)) else { throw CLIError.usage("--top-k needs an integer") }
                profile.topK = k
            case "--thinking":
                let v = try value(flag)
                guard v == "on" || v == "off" else { throw CLIError.usage("--thinking takes on or off") }
                profile.thinking = v == "on"
            case "--system": profile.system = try value(flag)
            default: throw CLIError.usage("unknown option \(flag)")
            }
        }
        let reserved = Set(store.list(includeCatalog: true).map(\.id))
        try ModelProfiles.add(profile, reserved: reserved, root: root)
        out("Saved profile \(profile.name) for \(profile.model)")
    default:
        throw CLIError.usage("noodle model profile add <name> --model <id> [--temperature N] [--top-p N] [--top-k N] [--min-p N] [--thinking on|off] [--system TEXT] " +
            "| list [--json] | rm <name>")
    }
}
