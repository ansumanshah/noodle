# NoodleRunnerVM

Builds `noodle-runner-vm`: one process per throwaway macOS runner VM (`run`), the base preparation window (`prepare`) and the agent inside the guest (`agent`), and `mac-run`, a headless macOS machine whose desktop helper agents reach through `noodle mcp` (`DesktopRun.swift`, `DesktopBridge.swift`, [ADR 0035](../../docs/architecture/overview.md#0035-guest-desktop-access)). See [ADR 0036](../../docs/architecture/overview.md#0036-disposable-macos-runner-vms).

## Dependencies

`NoodleCore`, `NoodleRunners`, `NoodleVM` (`macGuestConfiguration`). Needs the `com.apple.security.virtualization` entitlement. `noodle-machine` does not link any of this.
