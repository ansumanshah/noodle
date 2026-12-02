# NoodleRunners

GitHub Actions self-hosted runner store, policy, health checks, crash guard, workflow checks, toolchain detection and GitHub API client shared by `NoodleCLI` and `NoodleApp`.

## Dependencies

`NoodleCore`, Foundation and Darwin (`RunnerStore.swift`). Not linked into `noodled`.

## Tests

Covered by `tests/NoodleCoreTests` (`Runner*Tests.swift`, `ToolchainsTests.swift`) and `app/tests/NoodleAppTests/RunnerRowsTests.swift`.
