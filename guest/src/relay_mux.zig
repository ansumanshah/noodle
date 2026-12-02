//! `relay_mux`: every connection to one published TCP port over one long-lived stream, so a new connection is a
//! frame on an open link instead of a vsock connect, a fork and a handshake. Frames and limits are in
//! docs/architecture/protocol.md. One poll loop; all sockets are non-blocking and the stream writes block only
//! while the host drains it.
const std = @import("std");
const sys = @import("sys.zig");
const stream = @import("stream.zig");
const json = @import("json");

pub const max_conns = 128;
pub const window = 64 * 1024;
pub const max_payload = 16 * 1024;
const hdr_len = 9;

pub const Kind = struct {
    pub const open: u8 = 0;
    pub const data: u8 = 1;
    pub const eof: u8 = 2;
    pub const close: u8 = 3;
    pub const window: u8 = 4;
};

const Slot = struct {
    id: u32 = 0,
    fd: isize = -1,
    connecting: bool = false,
    read_done: bool = false, // socket EOF seen and eof sent
    host_eof: bool = false, // host finished writing
    wr_shut: bool = false,
    credit: u32 = window, // data bytes the host will still accept
    out_len: usize = 0,
};

var slots: [max_conns]Slot = undefined;
// Untouched pages cost nothing: only slots in use fault in their buffer.
var outbufs: [max_conns][window]u8 = undefined;
var inbuf: [hdr_len + max_payload + 64 * 1024]u8 = undefined;
var link: isize = -1;
var target: stream.RelayAddr = undefined;

fn send(id: u32, kind: u8, payload: []const u8) bool {
    var buf: [hdr_len + max_payload]u8 = undefined;
    std.mem.writeInt(u32, buf[0..4], id, .big);
    buf[4] = kind;
    std.mem.writeInt(u32, buf[5..9], @intCast(payload.len), .big);
    @memcpy(buf[hdr_len .. hdr_len + payload.len], payload);
    return sys.writeAll(link, buf[0 .. hdr_len + payload.len]) >= 0;
}

fn find(id: u32) ?*Slot {
    for (&slots) |*s| if (s.fd >= 0 and s.id == id) return s;
    return null;
}

fn index(s: *Slot) usize {
    return (@intFromPtr(s) - @intFromPtr(&slots[0])) / @sizeOf(Slot);
}

fn free(s: *Slot) void {
    sys.close(s.fd);
    s.* = .{};
}

/// Drop the connection and tell the host.
fn reset(s: *Slot) bool {
    const id = s.id;
    free(s);
    return send(id, Kind.close, "");
}

fn finishIfDone(s: *Slot) bool {
    if (s.read_done and s.wr_shut) return reset(s);
    return true;
}

/// Write buffered host bytes to the socket, return credit for what went out, half-close after the host's eof.
fn flush(s: *Slot) bool {
    if (s.connecting) return true;
    const out = &outbufs[index(s)];
    var sent: usize = 0;
    while (sent < s.out_len) {
        const n = sys.write(s.fd, out[sent..s.out_len]);
        if (n > 0) {
            sent += @intCast(n);
        } else if (n == -sys.E.AGAIN or n == -sys.E.INTR) {
            break;
        } else return reset(s);
    }
    if (sent > 0) {
        std.mem.copyForwards(u8, out[0 .. s.out_len - sent], out[sent..s.out_len]);
        s.out_len -= sent;
        var credit: [4]u8 = undefined;
        std.mem.writeInt(u32, &credit, @intCast(sent), .big);
        if (!send(s.id, Kind.window, &credit)) return false;
    }
    if (s.out_len == 0 and s.host_eof and !s.wr_shut) {
        _ = sys.shutdown(s.fd, 1);
        s.wr_shut = true;
        return finishIfDone(s);
    }
    return true;
}

fn open(id: u32) bool {
    if (find(id) != null) return true;
    for (&slots) |*s| {
        if (s.fd >= 0) continue;
        const fd = sys.socket(target.family(), sys.SOCK_STREAM | sys.SOCK_NONBLOCK, 0);
        if (fd < 0) return send(id, Kind.close, "");
        const rc = target.connect(fd);
        if (rc < 0 and rc != -115) { // EINPROGRESS
            sys.close(fd);
            return send(id, Kind.close, "");
        }
        s.* = .{ .id = id, .fd = fd, .connecting = rc < 0 };
        return true;
    }
    return send(id, Kind.close, ""); // full
}

/// One frame from the host. False ends the stream.
fn onFrame(id: u32, kind: u8, payload: []const u8) bool {
    if (kind == Kind.open) return open(id);
    const s = find(id) orelse return true;
    switch (kind) {
        Kind.data => {
            if (payload.len > window - s.out_len) return reset(s); // host broke its window
            @memcpy(outbufs[index(s)][s.out_len .. s.out_len + payload.len], payload);
            s.out_len += payload.len;
            return flush(s);
        },
        Kind.eof => {
            s.host_eof = true;
            return flush(s);
        },
        Kind.close => free(s),
        Kind.window => {
            if (payload.len == 4) s.credit +|= std.mem.readInt(u32, payload[0..4], .big);
        },
        else => return reset(s),
    }
    return true;
}

fn onSocket(s: *Slot, revents: i16) bool {
    if (s.connecting) {
        if (revents & (sys.POLLOUT | sys.POLLERR | sys.POLLHUP) == 0) return true;
        var err: i32 = 0;
        var len: u32 = 4;
        _ = sys.sc(.getsockopt, @intCast(s.fd), sys.SOL_SOCKET, 4, @intFromPtr(&err), @intFromPtr(&len), 0);
        if (err != 0) return reset(s);
        s.connecting = false;
        return flush(s);
    }
    if (revents & sys.POLLOUT != 0 and s.out_len > 0) {
        if (!flush(s)) return false;
        if (s.fd < 0) return true;
    }
    if (revents & (sys.POLLIN | sys.POLLERR | sys.POLLHUP) != 0 and !s.read_done and s.credit > 0) {
        var buf: [max_payload]u8 = undefined;
        const want = @min(buf.len, s.credit);
        const n = sys.read(s.fd, buf[0..want]);
        if (n > 0) {
            s.credit -= @intCast(n);
            return send(s.id, Kind.data, buf[0..@intCast(n)]);
        }
        if (n == 0) {
            s.read_done = true;
            if (!send(s.id, Kind.eof, "")) return false;
            return finishIfDone(s);
        }
        if (n != -sys.E.AGAIN and n != -sys.E.INTR) return reset(s);
    }
    return true;
}

pub fn serve(conn: isize, req: json.Value) i32 {
    const port: u16 = @intCast(req.intOr("port", 0));
    target = stream.RelayAddr.parse(req.strOr("ip", ""), port) orelse {
        stream.ackErr(conn, "bad ip", sys.E.INVAL);
        return 1;
    };
    if (!stream.ackOk(conn)) return 1;
    link = conn;
    for (&slots) |*s| s.* = .{};
    defer for (&slots) |*s| if (s.fd >= 0) free(s);
    var in_len: usize = 0;
    var pfds: [max_conns + 1]sys.PollFd = undefined;
    var ids: [max_conns + 1]u32 = undefined;
    var who: [max_conns + 1]usize = undefined;
    while (true) {
        pfds[0] = .{ .fd = @intCast(conn), .events = sys.POLLIN, .revents = 0 };
        var n: usize = 1;
        for (&slots, 0..) |*s, i| {
            if (s.fd < 0) continue;
            var ev: i16 = 0;
            if (s.connecting or s.out_len > 0) ev |= sys.POLLOUT;
            if (!s.connecting and !s.read_done and s.credit > 0) ev |= sys.POLLIN;
            if (ev == 0) continue; // nothing wanted: a hung-up peer would otherwise wake poll with POLLHUP forever
            pfds[n] = .{ .fd = @intCast(s.fd), .events = ev, .revents = 0 };
            ids[n] = s.id;
            who[n] = i;
            n += 1;
        }
        if (sys.poll(&pfds, n, -1) < 0) continue;
        for (pfds[1..n], ids[1..n], who[1..n]) |p, id, i| {
            const s = &slots[i];
            if (p.revents == 0 or s.fd < 0 or s.id != id) continue; // closed or replaced earlier in this pass
            if (!onSocket(s, p.revents)) return 0;
        }
        if (pfds[0].revents == 0) continue;
        const got = sys.read(conn, inbuf[in_len..]);
        if (got == -sys.E.INTR or got == -sys.E.AGAIN) continue;
        if (got <= 0) return 0;
        in_len += @intCast(got);
        var off: usize = 0;
        while (in_len - off >= hdr_len) {
            const h = inbuf[off .. off + hdr_len];
            const len = std.mem.readInt(u32, h[5..9], .big);
            if (len > max_payload) return 1;
            if (in_len - off < hdr_len + len) break;
            if (!onFrame(std.mem.readInt(u32, h[0..4], .big), h[4], inbuf[off + hdr_len .. off + hdr_len + len])) return 0;
            off += hdr_len + len;
        }
        std.mem.copyForwards(u8, inbuf[0 .. in_len - off], inbuf[off..in_len]);
        in_len -= off;
    }
}
