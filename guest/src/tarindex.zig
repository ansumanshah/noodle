//! Tar index (ADR 0030): every byte of a layer tar except regular file contents, so the exact tar can be
//! rebuilt from the unpacked tree. Records, little endian:
//!   'R' u32 len, then `len` raw bytes (headers, PAX and GNU blocks, padding, end-of-archive)
//!   'F' u64 size, u16 path length, path: the next `size` bytes are the contents of the file at `path`
//! Pure: no OS calls. Sinks and sources come from the caller.
const std = @import("std");

pub const max_path = 1024;

/// Records the stream. `raw` takes every byte the tar reader consumes; `content` marks the start of a file body,
/// whose bytes are skipped until `endContent`.
pub const Recorder = struct {
    ctx: *anyopaque,
    put: *const fn (ctx: *anyopaque, bytes: []const u8) bool,
    buf: [64 * 1024]u8 = undefined,
    len: usize = 0,
    paused: bool = false,
    failed: bool = false,

    pub fn raw(self: *Recorder, bytes: []const u8) void {
        if (self.paused or self.failed) return;
        var b = bytes;
        while (b.len > 0) {
            if (self.len == self.buf.len) self.flushRaw();
            const n = @min(b.len, self.buf.len - self.len);
            @memcpy(self.buf[self.len..][0..n], b[0..n]);
            self.len += n;
            b = b[n..];
        }
    }

    pub fn content(self: *Recorder, path: []const u8, size: u64) void {
        if (self.failed) return;
        if (path.len == 0 or path.len > max_path) {
            self.failed = true;
            return;
        }
        self.flushRaw();
        var h: [11]u8 = undefined;
        h[0] = 'F';
        std.mem.writeInt(u64, h[1..9], size, .little);
        std.mem.writeInt(u16, h[9..11], @intCast(path.len), .little);
        self.emit(&h);
        self.emit(path);
        self.paused = true;
    }

    pub fn endContent(self: *Recorder) void {
        self.paused = false;
    }

    /// False when any write failed: the index is unusable.
    pub fn finish(self: *Recorder) bool {
        self.flushRaw();
        return !self.failed;
    }

    fn flushRaw(self: *Recorder) void {
        if (self.len == 0) return;
        var h: [5]u8 = undefined;
        h[0] = 'R';
        std.mem.writeInt(u32, h[1..5], @intCast(self.len), .little);
        self.emit(&h);
        self.emit(self.buf[0..self.len]);
        self.len = 0;
    }

    fn emit(self: *Recorder, bytes: []const u8) void {
        if (!self.failed and !self.put(self.ctx, bytes)) self.failed = true;
    }
};

pub const Record = union(enum) { raw: u32, file: struct { size: u64, path: []const u8 } };

pub const Error = error{ BadIndex, Truncated };

/// Reads record headers from `src` (`fn read(*Src, []u8) usize`, 0 only at end). After `.raw` the caller reads
/// exactly that many bytes from `src` itself.
pub fn next(src: anytype, path_buf: *[max_path]u8) Error!?Record {
    var tag: [1]u8 = undefined;
    if (try readFull(src, &tag) == 0) return null;
    switch (tag[0]) {
        'R' => {
            var h: [4]u8 = undefined;
            if (try readFull(src, &h) != 4) return error.Truncated;
            return .{ .raw = std.mem.readInt(u32, &h, .little) };
        },
        'F' => {
            var h: [10]u8 = undefined;
            if (try readFull(src, &h) != 10) return error.Truncated;
            const n = std.mem.readInt(u16, h[8..10], .little);
            if (n == 0 or n > max_path) return error.BadIndex;
            if (try readFull(src, path_buf[0..n]) != n) return error.Truncated;
            return .{ .file = .{ .size = std.mem.readInt(u64, h[0..8], .little), .path = path_buf[0..n] } };
        },
        else => return error.BadIndex,
    }
}

pub fn readFull(src: anytype, buf: []u8) Error!usize {
    var off: usize = 0;
    while (off < buf.len) {
        const n = src.read(buf[off..]);
        if (n == 0) break;
        off += n;
    }
    return off;
}

// ----------------------------------------------------------------------------------- tests

const ListPut = struct {
    list: std.ArrayList(u8) = .empty,
    fn put(ctx: *anyopaque, bytes: []const u8) bool {
        const self: *ListPut = @ptrCast(@alignCast(ctx));
        self.list.appendSlice(std.testing.allocator, bytes) catch return false;
        return true;
    }
};

const SliceSrc = struct {
    data: []const u8,
    pos: usize = 0,
    fn read(self: *SliceSrc, buf: []u8) usize {
        const n = @min(buf.len, self.data.len - self.pos);
        @memcpy(buf[0..n], self.data[self.pos..][0..n]);
        self.pos += n;
        return n;
    }
};

test "index keeps headers and padding, skips file bodies, and rebuilds the exact stream" {
    var out: ListPut = .{};
    defer out.list.deinit(std.testing.allocator);
    var rec: Recorder = .{ .ctx = &out, .put = ListPut.put };
    const header: [512]u8 = @splat('H');
    const body = "hello";
    const pad: [507]u8 = @splat(0);
    const eoa: [1024]u8 = @splat(0);
    rec.raw(&header);
    rec.content("dir/a.txt", body.len);
    rec.raw(body); // a body read while paused is not stored
    rec.endContent();
    rec.raw(&pad);
    rec.raw(&eoa);
    try std.testing.expect(rec.finish());
    try std.testing.expect(std.mem.indexOf(u8, out.list.items, body) == null);

    // Rebuild with the body supplied from "disk".
    var src: SliceSrc = .{ .data = out.list.items };
    var path: [max_path]u8 = undefined;
    var rebuilt: std.ArrayList(u8) = .empty;
    defer rebuilt.deinit(std.testing.allocator);
    while (try next(&src, &path)) |r| switch (r) {
        .raw => |n| {
            const start = rebuilt.items.len;
            try rebuilt.resize(std.testing.allocator, start + n);
            try std.testing.expectEqual(@as(usize, n), try readFull(&src, rebuilt.items[start..]));
        },
        .file => |f| {
            try std.testing.expectEqualStrings("dir/a.txt", f.path);
            try std.testing.expectEqual(@as(u64, body.len), f.size);
            try rebuilt.appendSlice(std.testing.allocator, body);
        },
    };
    try std.testing.expectEqualSlices(u8, &(header ++ body.* ++ pad ++ eoa), rebuilt.items);
}

test "a truncated or unknown record is an error, never a short tar" {
    var path: [max_path]u8 = undefined;
    var bad: SliceSrc = .{ .data = "X" };
    try std.testing.expectError(error.BadIndex, next(&bad, &path));
    var short: SliceSrc = .{ .data = "F\x05\x00\x00" };
    try std.testing.expectError(error.Truncated, next(&short, &path));
    var empty_path: SliceSrc = .{ .data = "F\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" };
    try std.testing.expectError(error.BadIndex, next(&empty_path, &path));
}
