//! `mounts_restore`: mounts again what Linux dropped inside a moved bind folder.
//!
//! While a bind folder is away on the Mac, looking up a name in it fails, and Linux then detaches whatever is mounted
//! on that name (`-v .:/app -v deps:/app/node_modules` loses the volume). The folder comes back by itself; these do not.
const std = @import("std");
const sys = @import("sys.zig");
const util = @import("util.zig");
const container = @import("container.zig");
const inside = @import("mount_path.zig").inside;
const Value = @import("json").Value;

const stage_dir = "/run/remount";
const hang_ms = 2000;
const OPEN_TREE_CLONE = 1;
const AT_RECURSIVE = 0x8000;
const MOVE_MOUNT_F_EMPTY_PATH = 0x4;
const MOVE_MOUNT_T_EMPTY_PATH = 0x40;
const AT_STATX_DONT_SYNC = 0x4000;
const STATX_ATTR_MOUNT_ROOT = 0x2000;
const RESOLVE_NO_SYMLINKS = 0x04;

/// The target of the innermost bind folder around `target`.
fn bindFolder(mounts: []const Value, target: []const u8) ?[]const u8 {
    var best: ?[]const u8 = null;
    for (mounts) |m| {
        const folder = m.strOr("target", "");
        if (!std.mem.eql(u8, m.strOr("kind", "bind"), "bind") or !inside(target, folder)) continue;
        if (best == null or folder.len > best.?.len) best = folder;
    }
    return best;
}

/// Returns how many mounts could not be restored now. Runs in a forked job, never in PID 1's loop.
pub fn restore(id: []const u8) container.Fail!usize {
    const c = container.find(id) orelse return container.fail("no such container", .{}, sys.E.NOENT);
    if (c.state != .running) return container.fail("container is not running", .{}, sys.E.INVAL);
    const spec = try container.loadSpec(id);
    const ns = sys.pidfd_open(c.pid);
    if (ns < 0) return container.fail("open container", .{}, ns);
    defer sys.close(ns);
    _ = util.mkdirp(stage_dir, 0o700);
    const mounts = spec.list("mounts");
    var missing: usize = 0;
    // The host sorts mounts by depth, so a mount inside another one here finds it in place.
    for (mounts) |m| {
        const folder = bindFolder(mounts, m.strOr("target", "")) orelse continue;
        if (!restoreOne(ns, m, folder)) missing += 1;
    }
    return missing;
}

/// Each mount gets its own child: it changes namespaces, and one that fails or hangs must not stop the others.
fn restoreOne(ns: isize, m: Value, folder: []const u8) bool {
    var p: [2]i32 = undefined;
    if (sys.pipe2(&p, 0) < 0) return false;
    defer sys.close(p[0]);
    const child = sys.fork();
    if (child == 0) {
        sys.close(p[0]);
        work(p[1], ns, m, folder);
        sys.exit(0);
    }
    sys.close(p[1]);
    if (child < 0) return false;
    var pfd = [1]sys.PollFd{.{ .fd = p[0], .events = sys.POLLIN, .revents = 0 }};
    if (sys.poll(&pfd, 1, hang_ms) == 0) {
        util.log("mounts_restore: {s} hangs", .{m.strOr("target", "")});
        _ = sys.kill(child, sys.SIG.KILL); // not waited for: it may be stuck in the kernel. PID 1 reaps it.
        return false;
    }
    var buf: [380]u8 = undefined;
    const n = sys.read(p[0], &buf);
    var status: u32 = 0;
    while (sys.wait4(child, &status, 0) == -sys.E.INTR) {}
    if (n > 0) util.log("mounts_restore: {s}", .{buf[0..@intCast(n)]});
    return n == 0 and status == 0;
}

fn work(status_w: i32, ns: isize, m: Value, folder: []const u8) void {
    const die = container.childDie;
    const target = m.strOr("target", "");
    // Built in a private namespace first: a mount can only be copied from the namespace its source is in.
    if (sys.unshare(sys.CLONE.NEWNS) < 0) die(status_w, "unshare mount ns failed", .{});
    container.mnt(status_w, null, "/", null, sys.MS.REC | sys.MS.PRIVATE, null);
    container.mnt(status_w, "tmpfs", stage_dir, "tmpfs", sys.MS.NOSUID | sys.MS.NODEV, null);
    const stage = sys.open(stage_dir, sys.O.PATH | sys.O.DIRECTORY, 0);
    if (stage < 0) die(status_w, "open {s}: errno {d}", .{ stage_dir, -stage });
    if (std.mem.eql(u8, m.strOr("kind", "bind"), "bind")) {
        const probe = sys.openat2(sys.AT_FDCWD, util.zdup(m.strOr("source", "")).ptr, sys.O.RDONLY | sys.O.NONBLOCK, 0, RESOLVE_NO_SYMLINKS);
        if (probe < 0) die(status_w, "{s}: its folder is away: errno {d}", .{ target, -probe });
        sys.close(probe);
    }
    container.mountUser(status_w, stage, m, "/m");
    const tree = sys.sc(.open_tree, @bitCast(stage), @intFromPtr("m"), OPEN_TREE_CLONE | AT_RECURSIVE | sys.O.CLOEXEC, 0, 0, 0);
    if (tree < 0) die(status_w, "{s}: copy mount: errno {d}", .{ target, -tree });

    const rc = sys.setns(ns, sys.CLONE.NEWNS); // also makes the container's root this process's root
    if (rc < 0) die(status_w, "join container: errno {d}", .{-rc});
    const top = sys.openat2(sys.AT_FDCWD, util.zdup(folder).ptr, sys.O.PATH | sys.O.DIRECTORY, 0, sys.RESOLVE_NO_MAGICLINKS);
    if (top < 0) die(status_w, "{s}: errno {d}", .{ folder, -top });
    // The container could have put a link here while nothing was mounted: it must not lead out of the folder.
    // This lookup asks the Mac again, so a mount about to be dropped is dropped now and not after the check.
    const rel = std.mem.trim(u8, target[std.mem.trimEnd(u8, folder, "/").len..], "/");
    const fd = sys.openat2(top, util.zdup(rel).ptr, sys.O.PATH, 0, sys.RESOLVE_BENEATH | sys.RESOLVE_NO_MAGICLINKS);
    if (fd < 0) die(status_w, "{s}: errno {d}", .{ target, -fd });
    var stx: std.os.linux.Statx = undefined;
    const got = sys.sc(.statx, @bitCast(fd), @intFromPtr(""), sys.AT_EMPTY_PATH | AT_STATX_DONT_SYNC, 0, @intFromPtr(&stx), 0);
    if (got < 0) die(status_w, "stat {s}: errno {d}", .{ target, -got });
    if (@as(u64, @bitCast(stx.attributes)) & STATX_ATTR_MOUNT_ROOT != 0) return;
    const moved = sys.sc(.move_mount, @bitCast(tree), @intFromPtr(""), @bitCast(fd), @intFromPtr(""), MOVE_MOUNT_F_EMPTY_PATH | MOVE_MOUNT_T_EMPTY_PATH, 0);
    if (moved < 0) die(status_w, "mount {s}: errno {d}", .{ target, -moved });
}
