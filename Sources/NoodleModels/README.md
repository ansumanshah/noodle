# NoodleModels

Local model metadata, memory fit checks, storage location settings, Hugging Face helpers and mlx-serve launch and supervision rules shared by `NoodleCLI`, `NoodleEngine` and `NoodleApp`.

## Dependencies

`NoodleCore` and Foundation only. No SwiftUI, AppKit or SwiftNIO.

## Tests

Covered by `tests/NoodleCoreTests` (`LocalModel*`, `MLXServe*`, `Model*`) and `tests/NoodleEngineTests` (`DockerModelRunnerRouteTests`, `LocalModelRunnerTests`, `ModelPackLayoutTests`).
