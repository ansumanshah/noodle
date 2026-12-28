//! Which interface a container's networks get: the position in its list is the number in `eth<n>`.
const std = @import("std");

/// The container's own network is eth0, whatever joined before it: moves the others up and returns the first slot,
/// empty. Null when every slot is taken by another network.
pub fn firstSlot(comptime T: type, slots: []T, name: []const u8) ?*T {
    var end: usize = 0;
    while (end < slots.len and slots[end].used and !std.mem.eql(u8, slots[end].name[0..slots[end].nlen], name)) end += 1;
    if (end == slots.len) return null;
    std.mem.copyBackwards(T, slots[1 .. end + 1], slots[0..end]);
    slots[0] = .{};
    return &slots[0];
}

/// Whether one of these networks is `name` with this address. An address of a stopped container can belong to another by now.
pub fn holds(slots: anytype, name: []const u8, comptime family: []const u8, address: anytype) bool {
    const wanted = address orelse return false;
    for (slots) |*s| {
        if (!s.used or !std.mem.eql(u8, s.name[0..s.nlen], name)) continue;
        const held = @field(s, family) orelse continue;
        if (std.mem.eql(u8, &held, &wanted)) return true;
    }
    return false;
}

test "an address is held on its own network and in its own family" {
    const Slot = struct { used: bool = true, name: [8]u8 = "n".* ++ @as([7]u8, @splat(0)), nlen: u8 = 1, ip: ?[4]u8 = null, ip6: ?[16]u8 = null };
    const ip = [4]u8{ 10, 0, 0, 9 };
    var slots = [_]Slot{ .{ .used = false, .ip = ip }, .{ .ip = ip } };
    try std.testing.expect(holds(&slots, "n", "ip", @as(?[4]u8, ip)));
    try std.testing.expect(!holds(&slots, "m", "ip", @as(?[4]u8, ip)));
    try std.testing.expect(!holds(&slots, "n", "ip", @as(?[4]u8, .{ 10, 0, 0, 8 })));
    try std.testing.expect(!holds(&slots, "n", "ip", @as(?[4]u8, null)));
    try std.testing.expect(!holds(&slots, "n", "ip6", @as(?[16]u8, @splat(0))));
    slots[1].used = false;
    try std.testing.expect(!holds(&slots, "n", "ip", @as(?[4]u8, ip)));
}

test "a container's own network comes first" {
    const Slot = struct { used: bool = false, name: [8]u8 = undefined, nlen: u8 = 0 };
    var slots: [3]Slot = @splat(.{});
    for ([_][]const u8{ "a", "b" }, 0..) |name, i| {
        slots[i].used = true;
        slots[i].nlen = 1;
        slots[i].name[0] = name[0];
    }
    const own = firstSlot(Slot, &slots, "own").?;
    try std.testing.expect(own == &slots[0] and !own.used);
    try std.testing.expect(slots[1].name[0] == 'a' and slots[2].name[0] == 'b');
    own.used = true;
    own.nlen = 3;
    @memcpy(own.name[0..3], "own");
    // All slots taken: no room for another, and the one that is there keeps its place.
    try std.testing.expect(firstSlot(Slot, &slots, "new") == null);
    try std.testing.expect(firstSlot(Slot, &slots, "own") == &slots[0]);
    try std.testing.expect(slots[1].name[0] == 'a' and slots[2].name[0] == 'b');
}
