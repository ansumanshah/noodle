## What and why

## Test plan

Use the [feature map](../docs/ci.md#feature-map) to identify affected behaviors. Record the expected and observed result, tested revision and environment. Mark blocked or untested checks and why.

- [ ] `just test-unit` passes (and `just test-app` for app changes)
- [ ] Affected e2e cases pass (`tests/e2e.sh` area script)
- [ ] Docs updated if behaviour changed
