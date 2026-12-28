import Foundation

/// Compose throws away what `docker model pull` and `configure` print, and shows "exit status 1". Noodle's Compose is
/// started by a two-line script that leaves a second door to its error output open. Compose hands open descriptors to the
/// plugins it starts, so the model plugin can print its reason there.
public enum ComposeErrors {
    public static let variable = "NOODLE_COMPOSE_ERRORS"
    private static let descriptor = 9

    public static func file(_ paths: NoodlePaths) -> URL {
        Tools.directory(paths).appendingPathComponent("compose/docker-compose")
    }

    public static func script(_ paths: NoodlePaths) -> String {
        let compose = Tools.pluginDirectory(paths).appendingPathComponent("docker-compose").path.replacingOccurrences(of: "'", with: "'\\''")
        return "#!/bin/sh\n# Noodle: lets a failed model pull say why (ComposeErrors.swift).\n"
            + "[ -e /dev/fd/2 ] && { exec \(descriptor)>&2; export \(variable)=\(descriptor); }\nexec '\(compose)' \"$@\"\n"
    }

    /// What a link in Docker's plugin folder points to: the downloaded tool, or the script for Compose.
    public static func linkTarget(_ name: String, paths: NoodlePaths) throws -> URL {
        guard name == "docker-compose" else { return Tools.pluginDirectory(paths).appendingPathComponent(name) }
        let file = file(paths), text = script(paths)
        if (try? String(contentsOf: file, encoding: .utf8)) != text {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    /// For awk: only an error, once, on a line of its own. The plugin adds its usage text and says it twice, says a word
    /// about success too, and Compose draws its progress in a terminal where a new line does not go back to the left edge.
    public static let filter = #"""
    { sub(/.*\r/, "") }
    /^Error: |^noodle: / { on = 1 }
    /^Usage:/ { on = 0 }
    { sub(/^Error: /, "") }
    on && NF { printf "\r\n%s\r\n", $0; fflush() }
    """#

    /// Only these two lose their text. Compose reads the output of the others.
    public static func applies(to arguments: [String]) -> Bool { ["pull", "configure"].contains(arguments.first) }
}
