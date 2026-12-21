//! Landlock probe run inside an ordinary container (tests/e2e/docker-details.sh).
//! Prints `abi=N`, then restricts itself to no file reads and prints `read=ok` or `read=errno N`.
//! Static aarch64-linux, no libc. Build: zig build-exe -target aarch64-linux-none -O ReleaseSmall tests/probe/landlock.zig
const std = @import("std");
const linux = std.os.linux;

var out_buf: [64]u8 = undefined;

fn say(comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.bufPrint(&out_buf, fmt ++ "\n", args) catch return;
    _ = linux.write(1, s.ptr, s.len);
}

fn errno(rc: usize) i32 {
    return @intCast(@intFromEnum(linux.errno(rc)));
}

// Raw syscall numbers (asm-generic, same on aarch64).
const sys_create_ruleset = 444;
const sys_restrict_self = 446;
const access_fs_read_file: u64 = 1 << 2;
const create_ruleset_version: usize = 1;

pub fn main() void {
    const abi = linux.syscall3(@enumFromInt(sys_create_ruleset), 0, 0, create_ruleset_version);
    if (errno(abi) != 0) return say("abi=errno {d}", .{errno(abi)});
    say("abi={d}", .{abi});
    var attr: extern struct { handled_access_fs: u64 } = .{ .handled_access_fs = access_fs_read_file };
    const fd = linux.syscall3(@enumFromInt(sys_create_ruleset), @intFromPtr(&attr), @sizeOf(@TypeOf(attr)), 0);
    if (errno(fd) != 0) return say("ruleset=errno {d}", .{errno(fd)});
    _ = linux.prctl(@intFromEnum(linux.PR.SET_NO_NEW_PRIVS), 1, 0, 0, 0);
    const rc = linux.syscall2(@enumFromInt(sys_restrict_self), fd, 0);
    if (errno(rc) != 0) return say("restrict=errno {d}", .{errno(rc)});
    const f = linux.openat(linux.AT.FDCWD, "/etc/hostname", .{}, 0);
    if (errno(f) == 0) say("read=ok", .{}) else say("read=errno {d}", .{errno(f)});
}
