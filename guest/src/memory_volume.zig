//! Volumes kept in memory (`type=tmpfs` volumes): a volume mount in the spec with `options`.
const std = @import("std");
const sys = @import("sys.zig");
const util = @import("util.zig");
const container = @import("container.zig");
const mount_path = @import("mount_path.zig");
const Value = @import("json").Value;

pub fn detach(name: []const u8) void {
    const path = util.zf("{s}/volumes/{s}", .{ util.base, name });
    while (sys.umount2(path.ptr, mnt_detach | umount_nofollow) >= 0) {}
}
const mnt_detach = 2;
const umount_nofollow = 8;

fn inMemory(m: Value) bool {
    return std.mem.eql(u8, m.strOr("kind", ""), "volume") and m.get("options") != null and util.validVolumeName(m.strOr("source", ""));
}

/// Mounted by PID 1 for the first container that uses one, so the
/// containers that follow share it. Starts run one at a time, so nothing can come between the check and the mount.
pub fn mount(c: *container.Cont, spec: Value) container.Fail!void {
    for (spec.list("mounts")) |m| {
        if (!inMemory(m)) continue;
        c.memory_volumes = true;
        const name = m.strOr("source", "");
        const path = util.zf("{s}/volumes/{s}", .{ util.base, name });
        // `volumeInUse` also says yes when it cannot tell, so look whether there is a mount to share.
        if (mounted(path) and container.volumeInUse(c, name)) continue;
        detach(name);
        const made = util.mkdirp(path, 0o755);
        if (made < 0) return container.fail("create volume {s}", .{name}, made);
        const o = mount_path.options(util.arena(), m.strOr("options", "")) catch return container.fail("out of memory", .{}, sys.E.NOMEM);
        const rc = sys.mount("tmpfs", path.ptr, "tmpfs", o.flags & ~@as(usize, sys.MS.RDONLY), o.data.ptr);
        if (rc < 0) return container.fail("mount volume {s} in memory", .{name}, rc);
    }
}

fn mounted(path: [:0]const u8) bool {
    var volume: sys.Stat = undefined;
    var parent: sys.Stat = undefined;
    return sys.fstatat(sys.AT_FDCWD, path.ptr, &volume, sys.AT_SYMLINK_NOFOLLOW) == 0 and
        sys.fstatat(sys.AT_FDCWD, util.base ++ "/volumes", &parent, 0) == 0 and volume.dev != parent.dev;
}

/// The last container using a volume in memory has stopped: give the memory back.
pub fn release(c: *const container.Cont, spec: Value) void {
    for (spec.list("mounts")) |m| if (inMemory(m) and !container.volumeInUse(c, m.strOr("source", ""))) detach(m.strOr("source", ""));
}
