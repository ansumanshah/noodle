import Foundation

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(Data(("noodle-runner-vm: " + s + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
func folder(_ flag: String) -> URL {
    guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { fail("missing \(flag)") }
    return URL(fileURLWithPath: arguments[i + 1], isDirectory: true)
}

switch arguments.first {
case "run": macRun(base: folder("--base"), clone: folder("--clone"))
case "prepare": macPrepare(base: folder("--base"), share: folder("--share"))
case "agent": macAgent()
case "mac-run": macDesktopRun(Array(arguments.dropFirst()))
default: fail("usage: noodle-runner-vm run|prepare|agent|mac-run")
}
