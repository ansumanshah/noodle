//! `fs_poke`: make the guest kernel report an attribute change for paths the Mac just changed.
//!
//! virtiofs does not push host-side changes to the guest, so inotify watchers inside containers stay silent
//! when an editor saves on the Mac. The host lists changed paths (relative to /mnt/host) and this chmods each
//! one to the mode the host reports right now. The mode does not change; the kernel still emits IN_ATTRIB.
//! Never follows symlinks and never leaves /mnt/host.
const std = @import("std");
const sys = @import("sys.zig");
const util = @import("util.zig");
const mount_path = @import("mount_path.zig");

pub const max_paths = 256;
const RESOLVE_NO_SYMLINKS = 0x04;
const RESOLVE_BENEATH = 0x08;
const AT_STATX_FORCE_SYNC = 0x2000;
const STATX_TYPE = 0x1;
const STATX_MODE = 0x2;
const STATX_UID = 0x8;
const STATX_GID = 0x10;
const STATX_INO = 0x100;
const AT_STATX_DONT_SYNC = 0x4000;
const RESOLVE_CACHED = 0x20;

/// Share key first ("k<24 hex><r|w>"), then optional components. No empty, "." or ".." components, no NUL.
pub fn validRel(rel: []const u8) bool {
    if (rel.len < mount_path.key_len or rel.len > 4000 or std.mem.indexOfScalar(u8, rel, 0) != null) return false;
    if (!mount_path.validKey(rel[0..mount_path.key_len]) or (rel.len > mount_path.key_len and rel[mount_path.key_len] != '/')) return false;
    var parts = std.mem.splitScalar(u8, rel, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

pub const Result = enum { poked, missing, stale };

/// `stale`: the guest still holds a dentry for a name the Mac has since deleted or replaced (atomic save). virtiofs
/// keeps answering from that dentry for about a second, so a container reading the file right after the event
/// would see ENOENT. The caller revalidates it and pokes again.
pub fn poke(host_dir: isize, rel: []const u8) Result {
    if (!validRel(rel)) return .missing;
    // virtiofs shows a node as owned by whoever last asked the Mac about it and checks access against that, so a
    // root lookup or getattr here made a non-root container's own folder look root-owned and its next create failed
    // with EACCES. So: walk from the guest's cache only (a path a container just made is there), and fall back to a
    // real walk as the share folder's owner for a path the Mac made. Then act as the target's owner.
    const at = RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS | sys.RESOLVE_NO_MAGICLINKS;
    defer {
        _ = sys.setfsuid(0);
        _ = sys.setfsgid(0);
    }
    const key = rel[0..mount_path.key_len];
    var fd = sys.openat2(host_dir, util.zf("{s}", .{rel}).ptr, sys.O.PATH | sys.O.NOFOLLOW, 0, at | RESOLVE_CACHED);
    // A name the guest did not hold (or held past its timeout) was just looked up on the Mac.
    const fresh = fd == -sys.E.AGAIN;
    if (fresh) {
        const kfd = sys.openat2(host_dir, util.zf("{s}", .{key}).ptr, sys.O.PATH | sys.O.NOFOLLOW, 0, at | RESOLVE_CACHED);
        actAs(key, if (kfd >= 0) cachedOwner(kfd) else null);
        if (kfd >= 0) sys.close(kfd);
        fd = sys.openat2(host_dir, util.zf("{s}", .{rel}).ptr, sys.O.PATH | sys.O.NOFOLLOW, 0, at);
    }
    if (fd < 0) return .missing;
    defer sys.close(fd);
    actAs(key, cachedOwner(fd));
    var stx: std.os.linux.Statx = undefined;
    var rc = sys.sc(.statx, @bitCast(fd), @intFromPtr(""), sys.AT_EMPTY_PATH | AT_STATX_FORCE_SYNC, STATX_MODE | STATX_TYPE, @intFromPtr(&stx), 0);
    if (rc == -sys.E.NOENT or rc == -116) return .stale; // 116 = ESTALE
    // The root of a share rejects a forced getattr; its mode comes from the cache then.
    if (rc != 0) rc = sys.sc(.statx, @bitCast(fd), @intFromPtr(""), sys.AT_EMPTY_PATH, STATX_MODE | STATX_TYPE, @intFromPtr(&stx), 0);
    if (rc != 0) return .missing;
    // A replaced file still answers getattr through its old node but fails to open: that is the stale case. A name
    // the guest had to look up again is no exception: the Mac can hand back the old node for a replaced name (an
    // expired entry, as at the start of a container), and only an open shows it. The probe reaches a watcher as
    // open and close events.
    if (stx.mode & sys.S.IFMT == sys.S.IFREG) {
        const probe = sys.openat2(host_dir, util.zf("{s}", .{rel}).ptr, sys.O.RDONLY | sys.O.NOFOLLOW | sys.O.NONBLOCK, 0, RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS | sys.RESOLVE_NO_MAGICLINKS);
        if (probe == -sys.E.NOENT or probe == -116) return .stale;
        if (probe >= 0) sys.close(probe);
    }
    if (sys.chmodFd(fd, stx.mode & 0o7777) >= 0) return .poked;
    // Not this owner's file after all (a remembered owner, or another user's): as root, accepting the flip.
    _ = sys.setfsuid(0);
    _ = sys.setfsgid(0);
    if (sys.chmodFd(fd, stx.mode & 0o7777) >= 0) return .poked;
    // The root of a share refuses every attribute change (chmod, chown, utimens: EPERM), so a watcher on the
    // top folder of a bind mount only hears about files that still exist, not about deletions directly inside it.
    return .missing;
}

const Owner = struct { uid: u32, gid: u32 };
const Remembered = struct { key: [mount_path.key_len]u8 = undefined, owner: ?Owner = null };
/// The last non-root owner seen per share (pokeAll runs on one thread, so no lock): the cached owner reads root after any root request, and acting as root
/// again would keep the folder root-owned for the container.
var remembered: [32]Remembered = @splat(.{});
var next_slot: usize = 0;

/// The owner the guest kernel holds for `fd`, read without asking the Mac.
fn cachedOwner(fd: isize) ?Owner {
    var stx: std.os.linux.Statx = undefined;
    if (sys.sc(.statx, @bitCast(fd), @intFromPtr(""), sys.AT_EMPTY_PATH | AT_STATX_DONT_SYNC, STATX_UID | STATX_GID, @intFromPtr(&stx), 0) != 0) return null;
    return .{ .uid = stx.uid, .gid = stx.gid };
}

/// Switches this thread's filesystem ids to `seen` when it is not root, else to the share's last non-root owner.
fn actAs(key: []const u8, seen: ?Owner) void {
    var slot: ?*Remembered = null;
    for (&remembered) |*r| if (r.owner != null and std.mem.eql(u8, &r.key, key)) {
        slot = r;
        break;
    };
    var owner = seen;
    if (owner != null and owner.?.uid != 0) {
        if (slot == null) {
            slot = &remembered[next_slot];
            next_slot = (next_slot + 1) % remembered.len;
            @memcpy(&slot.?.key, key);
        }
        slot.?.owner = owner;
    } else if (slot) |r| owner = r.owner;
    const o = owner orelse return;
    _ = sys.setfsuid(0); // back to root first: only root may switch to another id
    _ = sys.setfsgid(o.gid);
    _ = sys.setfsuid(o.uid);
}

const RENAME_NOREPLACE = 1;

/// What the guest already holds for `path`, read without asking the Mac.
fn cachedStat(host_dir: isize, path: [*:0]const u8) ?std.os.linux.Statx {
    const fd = sys.openat2(host_dir, path, sys.O.PATH | sys.O.NOFOLLOW, 0, RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS | sys.RESOLVE_NO_MAGICLINKS | RESOLVE_CACHED);
    if (fd < 0) return null;
    defer sys.close(fd);
    var stx: std.os.linux.Statx = undefined;
    if (sys.sc(.statx, @bitCast(fd), @intFromPtr(""), sys.AT_EMPTY_PATH | AT_STATX_DONT_SYNC, STATX_INO | STATX_UID | STATX_GID, @intFromPtr(&stx), 0) != 0) return null;
    return stx;
}

/// Make the guest ask the Mac again about one name: looking up a rename target always revalidates its dentry.
/// Renaming a path onto itself with NOREPLACE does that and is harmless on disk (for a deleted name the guest may
/// send FUSE_RENAME2 name->name, which the Mac refuses). Acts as the owner the guest already holds for the name,
/// so the lookup does not hand it to someone else. False when the lookup could not be made (EACCES).
fn revalidate(host_dir: isize, rel: []const u8) bool {
    const path = util.zf("{s}", .{rel}).ptr;
    defer {
        _ = sys.setfsuid(0);
        _ = sys.setfsgid(0);
    }
    const held = cachedStat(host_dir, path);
    actAs(rel[0..mount_path.key_len], if (held) |s| .{ .uid = s.uid, .gid = s.gid } else null);
    const dir: usize = @bitCast(host_dir);
    const rc = sys.sc(.renameat2, dir, @intFromPtr(path), dir, @intFromPtr(path), RENAME_NOREPLACE, 0);
    return rc == 0 or rc == -sys.E.EXIST or rc == -sys.E.NOENT or rc == -116; // 116 = ESTALE
}

/// Revalidates the folders above `rel`, top down. True if any of them now is a different node (swapped on the Mac).
fn revalidateParents(host_dir: isize, rel: []const u8, ok: *bool) bool {
    var changed = false;
    var end: usize = mount_path.key_len;
    while (std.mem.indexOfScalarPos(u8, rel, end + 1, '/')) |slash| {
        end = slash;
        const path = util.zf("{s}", .{rel[0..end]}).ptr;
        const before = cachedStat(host_dir, path);
        if (!revalidate(host_dir, rel[0..end])) ok.* = false;
        const after = cachedStat(host_dir, path);
        if (before == null or after == null or before.?.ino != after.?.ino) changed = true;
    }
    return changed;
}

var last_drop_ns: u64 = 0;
const drop_interval_ns = 100 * std.time.ns_per_ms;

pub const Outcome = struct { poked: usize = 0, stale: usize = 0 };

/// Poke every path, revalidating the ones the guest holds an outdated dentry for. Where that fails, drop the
/// dentry cache (rate limited); `stale` counts paths still outdated, which the host sends again.
pub fn pokeAll(paths: []const []const u8) Outcome {
    const dir = sys.open("/mnt/host", sys.O.PATH | sys.O.DIRECTORY, 0);
    if (dir < 0) return .{};
    defer sys.close(dir);
    var n: usize = 0;
    var failed: [max_paths][]const u8 = undefined;
    var failed_n: usize = 0;
    for (paths[0..@min(paths.len, max_paths)]) |p| {
        var result = poke(dir, p);
        var ok = true;
        if (result == .stale) {
            ok = revalidate(dir, p);
            result = poke(dir, p);
            // The name itself was not enough: a folder above it may have been swapped.
            if (result != .poked and revalidateParents(dir, p, &ok)) {
                if (!revalidate(dir, p)) ok = false;
                result = poke(dir, p);
            }
        }
        if (result == .stale or !ok) {
            failed[failed_n] = p;
            failed_n += 1;
        } else if (result == .poked) n += 1;
    }
    if (failed_n == 0) return .{ .poked = n };
    util.log("fs_poke: {d} paths could not be revalidated", .{failed_n});
    // Rate limited: dropping dentries also cools the caches of unrelated trees.
    const now = sys.boottime_ns();
    if (now -% last_drop_ns > drop_interval_ns) {
        last_drop_ns = now;
        // Twice: the first pass only clears the referenced flag on dentries used recently, which ours just were.
        _ = util.writeSys("/proc/sys/vm/drop_caches", "2");
        _ = util.writeSys("/proc/sys/vm/drop_caches", "2");
    }
    var still: usize = 0;
    for (failed[0..failed_n]) |p| {
        switch (poke(dir, p)) {
            .poked => n += 1,
            .stale => still += 1,
            .missing => {},
        }
    }
    return .{ .poked = n, .stale = still };
}

test "poke paths stay inside a share" {
    const k = "k0123456789abcdef01234567w";
    try std.testing.expect(validRel(k));
    try std.testing.expect(validRel(k ++ "/src/app.js"));
    try std.testing.expect(!validRel(""));
    try std.testing.expect(!validRel("/etc/passwd"));
    try std.testing.expect(!validRel(k ++ "/../x"));
    try std.testing.expect(!validRel(k ++ "//x"));
    try std.testing.expect(!validRel(k ++ "/./x"));
    try std.testing.expect(!validRel(k ++ "x/y"));
    try std.testing.expect(!validRel("other"));
    try std.testing.expect(!validRel("sabc_0/x"));
    try std.testing.expect(!validRel(k ++ "/a\x00b"));
}
