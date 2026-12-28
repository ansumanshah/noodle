import Foundation

func selfDirectory() -> String {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buf = [CChar](repeating: 0, count: Int(size))
    _NSGetExecutablePath(&buf, &size)
    return URL(fileURLWithPath: String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)).resolvingSymlinksInPath().deletingLastPathComponent().path
}

func noodledPath() -> String {
    let places = noodledPlaces(beside: selfDirectory(), home: NSHomeDirectory())
    return places.first(where: FileManager.default.isExecutableFile) ?? which("noodled") ?? places[0]
}

/// Beside this command, in the app this command is part of, then in the installed app: a copy of `noodle` elsewhere on the PATH has no engine next to it.
func noodledPlaces(beside folder: String, home: String) -> [String] {
    let bundled = URL(fileURLWithPath: folder).deletingLastPathComponent().appendingPathComponent("MacOS/noodled").path
    return [folder + "/noodled", bundled] + ["/Applications", home + "/Applications"].map { $0 + "/Noodle.app/Contents/MacOS/noodled" }
}
