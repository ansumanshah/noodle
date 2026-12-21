import Testing
import NoodleCore
@testable import NoodleEngine

/// An exec that never ran reports Docker's codes: 127 for a missing command, 126 for anything else.
@Suite struct ExecExitCodeTests {
    @Test(arguments: [
        ("exec: \"nope\": executable file not found in $PATH", 127),
        ("exec: \"/bin/nope\": no such file or directory (errno 2)", 127),
        ("unable to find user e2e-nobody: no matching entries in passwd file", 126),
        ("exec: \"/etc/hosts\": permission denied (errno 13)", 126),
    ])
    func exitCode(message: String, code: Int) {
        #expect(Engine.execStartExitCode(GuestError(message, errno: 2)) == code)
    }
}
