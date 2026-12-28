import Foundation
import NoodleCore

/// `handleSignals: false` is for callers that own the process's signals (the runners helper) and cancel `child` themselves.
func downloadTool(_ arguments: [String], child: ToolDownloadProcess = ToolDownloadProcess(), handleSignals: Bool = true) throws -> ToolDownloadProcess.Result {
    // macOS 27.3's curl exits 0 after an error `--retry` does not retry (404, refused, DNS). Retrying every error keeps the code.
    let arguments = ["--retry", "3", "--retry-all-errors", "--retry-delay", "1"] + arguments
    guard handleSignals else { return try child.run(executable: "/usr/bin/curl", arguments: arguments) }
    let signals = StopSignals { child.cancel($0) }
    defer { signals.restore() }
    return try child.run(executable: "/usr/bin/curl", arguments: arguments)
}
