const std = @import("std");

pub fn valid(path: []const u8) bool {
    if (path.len == 0 or path[0] != '/' or std.mem.indexOfScalar(u8, path, 0) != null) return false;
    var parts = std.mem.tokenizeScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

/// `/mnt/host/k<24 hex><r|w>` (a folder the host shared), optionally followed by one file name.
pub fn validShare(src: []const u8) bool {
    const prefix = "/mnt/host/";
    if (!std.mem.startsWith(u8, src, prefix)) return false;
    const rest = src[prefix.len..];
    if (!validKey(rest[0..@min(rest.len, key_len)])) return false;
    if (rest.len == key_len) return true;
    if (rest[key_len] != '/' or rest.len <= key_len + 1) return false;
    const name = rest[key_len + 1 ..];
    return !std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..") and
        std.mem.indexOfScalar(u8, name, '/') == null and std.mem.indexOfScalar(u8, name, 0) == null;
}

pub const key_len = 26;

pub fn validKey(k: []const u8) bool {
    if (k.len != key_len or k[0] != 'k' or (k[key_len - 1] != 'r' and k[key_len - 1] != 'w')) return false;
    for (k[1 .. key_len - 1]) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    return true;
}

pub const Options = struct { flags: usize, data: [:0]const u8 };

const flag_names = [_]struct { name: []const u8, flag: usize, set: bool }{
    .{ .name = "ro", .flag = 1, .set = true },                   .{ .name = "rw", .flag = 1, .set = false },
    .{ .name = "nosuid", .flag = 2, .set = true },               .{ .name = "suid", .flag = 2, .set = false },
    .{ .name = "nodev", .flag = 4, .set = true },                .{ .name = "dev", .flag = 4, .set = false },
    .{ .name = "noexec", .flag = 8, .set = true },               .{ .name = "exec", .flag = 8, .set = false },
    .{ .name = "sync", .flag = 16, .set = true },                .{ .name = "async", .flag = 16, .set = false },
    .{ .name = "dirsync", .flag = 128, .set = true },            .{ .name = "noatime", .flag = 1024, .set = true },
    .{ .name = "atime", .flag = 1024, .set = false },            .{ .name = "nodiratime", .flag = 2048, .set = true },
    .{ .name = "diratime", .flag = 2048, .set = false },         .{ .name = "relatime", .flag = 1 << 21, .set = true },
    .{ .name = "norelatime", .flag = 1 << 21, .set = false },    .{ .name = "strictatime", .flag = 1 << 24, .set = true },
    .{ .name = "nostrictatime", .flag = 1 << 24, .set = false },
};

/// Splits `noexec,size=1024` into mount flags and the file system's own data. A later flag wins.
pub fn options(a: std.mem.Allocator, text: []const u8) !Options {
    var flags: usize = 0;
    var data: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, text, ',');
    next: while (it.next()) |o| {
        for (flag_names) |f| if (std.mem.eql(u8, o, f.name)) {
            if (f.set) flags |= f.flag else flags &= ~f.flag;
            continue :next;
        };
        if (data.items.len > 0) try data.append(a, ',');
        try data.appendSlice(a, o);
    }
    try data.append(a, 0);
    return .{ .flags = flags, .data = data.items[0 .. data.items.len - 1 :0] };
}

test "mount options split into flags and data, and the last flag wins" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const o = try options(arena.allocator(), "noexec,nosuid,nodev,exec,size=1024,ro,mode=1770");
    try std.testing.expectEqual(@as(usize, 1 | 2 | 4), o.flags);
    try std.testing.expectEqualStrings("size=1024,mode=1770", o.data);
    try std.testing.expectEqualStrings("", (try options(arena.allocator(), "")).data);
}

/// `target` is strictly inside `folder`; both are absolute.
pub fn inside(target: []const u8, folder: []const u8) bool {
    const f = std.mem.trimEnd(u8, folder, "/");
    return target.len > f.len + 1 and std.mem.startsWith(u8, target, f) and target[f.len] == '/';
}

test "only paths strictly inside a folder count" {
    try std.testing.expect(inside("/app/node_modules", "/app"));
    try std.testing.expect(inside("/app/a/b", "/app/"));
    try std.testing.expect(inside("/x", "/"));
    try std.testing.expect(!inside("/app", "/app"));
    try std.testing.expect(!inside("/app/", "/app"));
    try std.testing.expect(!inside("/app2/x", "/app"));
}

test "mount targets reject traversal and embedded NUL" {
    try std.testing.expect(valid("/etc/hosts"));
    try std.testing.expect(valid("/"));
    try std.testing.expect(!valid("relative"));
    try std.testing.expect(!valid("/etc/../host"));
    try std.testing.expect(!valid("/etc/./host"));
    try std.testing.expect(!valid("/etc/hosts\x00/escape"));
}

test "bind sources must be a registered share key, optionally with one file name" {
    const k = "/mnt/host/k0123456789abcdef01234567w";
    try std.testing.expect(validShare(k));
    try std.testing.expect(validShare(k ++ "/file name"));
    try std.testing.expect(validShare("/mnt/host/k0123456789abcdef01234567r/f"));
    try std.testing.expect(!validShare(k ++ "/"));
    try std.testing.expect(!validShare(k ++ "/.."));
    try std.testing.expect(!validShare(k ++ "/a/b"));
    try std.testing.expect(!validShare(k ++ "/file\x00name"));
    try std.testing.expect(!validShare(k ++ "/../secret"));
    try std.testing.expect(!validShare("/mnt/host"));
    try std.testing.expect(!validShare("/mnt/host/"));
    try std.testing.expect(!validShare("/mnt/host/k0123456789abcdef01234567x"));
    try std.testing.expect(!validShare("/mnt/host/k0123456789ABCDEF01234567w"));
    try std.testing.expect(!validShare("/mnt/host/k0123456789abcdef0123456w"));
    try std.testing.expect(!validShare("/mnt/host/sabcd_2"));
    try std.testing.expect(!validShare("/mnt/hostk0123456789abcdef01234567w"));
}
