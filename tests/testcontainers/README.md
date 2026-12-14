# Testcontainers suites

Real Postgres, MongoDB and LocalStack containers through the Java and Python libraries, with Ryuk on.
Run by `tests/e2e/testcontainers.sh`: `E2E_ONLY_FILES=testcontainers tests/e2e.sh`. Needs `uv`, `mise` (Gradle and Java) and a network.

No test stops its containers: the e2e check proves Ryuk removes them after the test process exits. The Python suite exits without running its exit hooks, since testcontainers-python stops Ryuk on a clean exit; Java's privileged Ryuk runs unprivileged on Noodle.
LocalStack stays on the 4.x community line; images after it need a LocalStack account token.
