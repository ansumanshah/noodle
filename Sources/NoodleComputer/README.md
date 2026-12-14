# NoodleComputer

Builds `noodle-computer`, the desktop helper that runs **inside** a macOS machine, never on the host (ADR 0035). It listens on vsock port 1040 and answers only the host, one JSON object per line: `tree`, `screenshot`, `click`, `type`, `key`, `scroll`, `hello`.

- `ComputerText.swift`: request parsing, key names, tree lines. Pure, tested in `ComputerTextTests`.
- `Desktop.swift`, `AX.swift`: the accessibility tree and ref table, presses through `AXPress`/`AXOpen`.
- `Input.swift`: CGEvent clicks, Unicode typing, keys, scroll wheel, posted to the guest's window server.
- `Screenshot.swift`: ScreenCaptureKit, main display at 1x, PNG.

Install it into a shut-down machine with `scripts/mac-machine-computer-use.sh`; it runs as a LaunchAgent of the logged-in user and needs Accessibility and Screen Recording, granted once in the base machine. System frameworks only.
