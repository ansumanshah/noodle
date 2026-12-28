# NoodleRunners

GitHub Actions self-hosted runner store, policy, health checks, crash guard, workflow checks, toolchain detection and GitHub API client shared by `NoodleCLI` and `NoodleApp`.

## Dependencies

`NoodleCore`, Foundation and Darwin (`RunnerStore.swift`). Not linked into `noodled`.

`Jenkins/` reads a Jenkins over its JSON API: recent builds of every job and the end of a log. It has no request that changes anything, sends a token without https only to this Mac or a private network, and follows no redirect to another server.

`GitHub/` reads recent runs and their jobs from github.com or a company's GitHub server, with the sign-in git has for that host. `Argo/` reads the applications of an Argo CD. Neither has a request that changes anything. `Services/` holds what these share: the https rule for addresses, bounded reading and no redirects to another server.

## Tests

Covered by `tests/NoodleCoreTests` (`Runner*Tests.swift`, `ToolchainsTests.swift`) and `app/tests/NoodleAppTests/RunnerRowsTests.swift`.

`RunnerVM.swift` holds the throwaway macOS VM setting, clone and host/guest socket protocol (ADR 0036), also linked into `noodle-runner-vm`.
