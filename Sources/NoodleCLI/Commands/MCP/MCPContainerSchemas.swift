import Foundation

/// The `container_*` tool list. Their argument names are also the only ones `MCPContainerTools` accepts.
extension MCPContainerTools {
    static var tools: [[String: Any]] {
        let container: [String: Any] = ["type": "string", "description": "Container name, as container_run or container_list gave it."]
        let env: [String: Any] = ["type": "array", "items": ["type": "string"], "description": "NAME=VALUE entries."]
        func words(_ description: String) -> [String: Any] { ["type": "array", "items": ["type": "string"], "description": description] }
        func number(_ description: String) -> [String: Any] { ["type": "integer", "description": description] }
        func tool(_ name: String, _ description: String, readOnly: Bool, destructive: Bool = false,
                  _ properties: [String: Any], required: [String] = []) -> [String: Any] {
            ["name": name, "description": description,
             "annotations": ["readOnlyHint": readOnly, "destructiveHint": destructive],
             "inputSchema": ["type": "object", "required": required, "properties": properties, "additionalProperties": false]]
        }
        return [
            tool("container_list", "List containers with name, image, state and published ports. Environment values are never shown. "
                 + "Only the ones marked \"yours\" can be used with container_exec and container_remove.", readOnly: true,
                 ["all": ["type": "boolean", "description": "Also list stopped containers."]]),
            tool("container_run", "Start a throwaway test container in the background and wait until it is ready. The image is pulled when "
                 + "missing. Returns the name and the 127.0.0.1 address of each port. Leave the host port out to get a free one. "
                 + "Redis on a free port: {\"image\":\"redis:8-alpine\",\"ports\":[\"6379\"]}. Postgres: {\"image\":\"postgres:17-alpine\","
                 + "\"ports\":[\"5432\"],\"env\":[\"POSTGRES_PASSWORD=test\"]}. Remove it with container_remove when done. "
                 + "Mounting host folders, privileged mode and the host network are not possible.", readOnly: false,
                 ["image": ["type": "string", "description": "Image reference, such as redis:8-alpine."],
                  "name": ["type": "string", "description": "Name for the container. A random one when left out."],
                  "ports": words("CONTAINER_PORT or HOST_PORT:CONTAINER_PORT, TCP, published on 127.0.0.1 only."),
                  "env": env,
                  "command": words("Command and arguments instead of the image's own, one per entry. No shell is added."),
                  "memory_mb": number("Memory limit in MB."),
                  "wait_seconds": number("How long to wait for the ports or health check (default 60, at most 600, 0 does not wait).")],
                 required: ["image"]),
            tool("container_exec", "Run a command in a running container made by container_run, for example to load test data. "
                 + "No shell is added: for pipes use [\"sh\",\"-c\",\"...\"]. Feed input with stdin. Fill Redis: "
                 + "{\"container\":\"r\",\"command\":[\"redis-cli\"],\"stdin\":\"SET a 1\\nSET b 2\\n\"}. Query Postgres: "
                 + "{\"container\":\"pg\",\"command\":[\"psql\",\"-U\",\"postgres\",\"-c\",\"select 1\"]}. "
                 + "Each of stdout and stderr is cut to its last 64 KB.", readOnly: false, destructive: true,
                 ["container": container, "command": words("Program and arguments, one per entry."), "env": env,
                  "stdin": ["type": "string", "description": "Text given to the command as standard input."],
                  "timeout_seconds": number("Time limit (default 60, at most 600).")], required: ["container", "command"]),
            tool("container_logs", "Read the last log lines of a container, cut to the last 64 KB.", readOnly: true,
                 ["container": container, "tail": number("Number of lines (default 100).")], required: ["container"]),
            tool("container_remove", "Stop and remove a container made by container_run, with its anonymous volumes. Its data is lost.",
                 readOnly: false, destructive: true, ["container": container], required: ["container"]),
        ]
    }
}
