import Foundation
import NoodleCore

/// Internal entry point used only by Docker plugin stubs. Leave argv, environment and stdin intact.
func cmdToolPlugin(_ args: [String]) -> Never {
    guard args.count >= 3, let metadata = LazyToolPlugin.metadata(args[0]) else { die("invalid Docker plugin invocation", code: 2) }
    let name = args[0]
    let original = Array(args.dropFirst(3))
    if original == ["docker-cli-plugin-metadata"] { out(metadata); exit(0) }
    let link = URL(fileURLWithPath: args[2])
    if name == Tools.modelPlugin, ComposeErrors.applies(to: original) { printErrorsWhereComposeDoes() }
    toolsInstall(names: [name], link: false, lazy: true, lazyLink: link, handoff: {
        let managed = Tools.pluginDirectory(paths).appendingPathComponent(name)
        let executable = (try? ComposeErrors.linkTarget(name, paths: paths)) ?? managed
        if name == Tools.modelPlugin { prepareModelToolEnvironment(original: original) }
        var argv = ([link.path] + original).map { strdup($0) }
        argv.append(nil)
        execv(executable.path, &argv)
        die("cannot execute \(name): \(String(cString: strerror(errno)))", code: 126)
    })
    die("plugin handoff did not execute", code: 126)
}

/// See `ComposeErrors`. Without Noodle's script (another Compose), the terminal still shows the reason.
private func printErrorsWhereComposeDoes() {
    if let descriptor = env[ComposeErrors.variable].flatMap(Int32.init), descriptor > 2, fcntl(descriptor, F_GETFD) >= 0 {
        return printErrors(to: descriptor)
    }
    var current = stat(), null = stat()
    guard fstat(STDERR_FILENO, &current) == 0, stat("/dev/null", &null) == 0, current.st_rdev == null.st_rdev, current.st_ino == null.st_ino else { return }
    var path = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(getppid(), &path, UInt32(path.count)) > 0, String(cString: path).contains("compose") else { return }
    let terminal = open("/dev/tty", O_WRONLY | O_NOCTTY | O_CLOEXEC)
    if terminal >= 0 { printErrors(to: terminal) }
}

/// The filter outlives this process, which becomes the plugin, and ends with it. It also holds the plugin's output, which
/// Compose reads to the end: so the reason is printed before Compose says "exit status 1".
private func printErrors(to descriptor: Int32) {
    let filter = Process(), errors = Pipe()
    filter.executableURL = URL(fileURLWithPath: "/usr/bin/awk")
    filter.arguments = [ComposeErrors.filter]
    filter.standardInput = errors
    filter.standardOutput = FileHandle(fileDescriptor: descriptor)
    filter.standardError = FileHandle(fileDescriptor: STDOUT_FILENO)
    guard (try? filter.run()) != nil else { return }
    dup2(errors.fileHandleForWriting.fileDescriptor, STDERR_FILENO)
    try? errors.fileHandleForWriting.close()
}

func installPluginStubs(cli: URL, only names: Set<String>) throws {
    let fm = FileManager.default
    let installLock = try ToolInstallLock(paths: paths)
    defer { withExtendedLifetime(installLock) {} }
    // Repair every owned stub, including dangling links and stubs in another Docker config.
    let receipt = setupReceipt()
    for key in receipt.keys where key.hasPrefix("link:") {
        let link = URL(fileURLWithPath: String(key.dropFirst(5)))
        let name = link.lastPathComponent
        if LazyToolPlugin.metadata(name) != nil, LazyToolPlugin.ownsStub(link, name: name, paths: paths, receipt: receipt) {
            try writePluginStub(name, cli: cli)
        }
    }
    guard !names.isEmpty else { return }
    let directory = dockerConfigDirectory.appendingPathComponent("cli-plugins")
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let existing = Set(try fm.contentsOfDirectory(atPath: directory.path))
    for name in Tools.linksToCreate(existing: existing) where names.contains(name) {
        let stub = try writePluginStub(name, cli: cli)
        let link = directory.appendingPathComponent(name)
        try fm.createSymbolicLink(at: link, withDestinationURL: stub)
        do {
            try setupRecordLink(link, target: stub.path)
        } catch {
            try? fm.removeItem(at: link); throw error
        }
        out("\(name): ready to download on first use")
    }
}

@discardableResult
func writePluginStub(_ name: String, cli: URL) throws -> URL {
    let directory = LazyToolPlugin.directory(paths)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let stub = directory.appendingPathComponent(name)
    try LazyToolPlugin.script(name, cli: cli, paths: paths).write(to: stub, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
    return stub
}
