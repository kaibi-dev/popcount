//! Local private-simulation mailbox. The host responds before deleting
//! request.json. A missing final acknowledgement makes this client unusable.
const std = @import("std");
const common = @import("common.zig");
const Context = common.Context;
const Node = common.Node;
const out = common.out;
const Text = common.Text;

pub fn hostError(message: Text) error{ ClockFailure, HostException } {
    if (std.mem.find(u8, message, "Native simulation clock failed to advance") != null) return error.ClockFailure;
    return error.HostException;
}

pub const Channel = struct {
    dir: std.Io.Dir,
    host: Node,
    pending: bool = false,
    pub fn open(c: Context, path: Text) !Channel {
        const dir = try common.cwd().openDir(c.io, path, .{});
        errdefer dir.close(c.io);
        const host = try c.json(dir, "host.json", 64 * 1024);
        if (try host.read(u32, "schema") != 1 or !host.get("status").is("ready") or !host.get("session").nonempty()) return error.PrivateHostNotReady;
        _ = try host.read(u31, "next");
        return .{ .dir = dir, .host = host };
    }
    fn publish(self: *Channel, c: Context, q: Node, token: Text) !void {
        const bytes = try std.json.Stringify.valueAlloc(c.a, q.v, .{});
        if (bytes.len > 262144) return error.PrivateCommandTooLarge;
        const name = try std.fmt.allocPrint(c.a, "{s}.tmp", .{token});
        {
            errdefer std.log.err("Could not write private command {s}", .{name});
            const f = try self.dir.createFile(c.io, name, .{ .exclusive = true });
            errdefer self.dir.deleteFile(c.io, name) catch {};
            defer f.close(c.io);
            try f.writeStreamingAll(c.io, bytes);
        }
        errdefer self.dir.deleteFile(c.io, name) catch {};
        errdefer std.log.err("Could not publish {s} as request.json", .{name});
        try self.dir.renamePreserve(name, self.dir, "request.json", c.io);
    }
    pub fn call(self: *Channel, c: Context, fields: anytype) !Node {
        if (self.pending) return error.PrivateCommandUnresolved;
        const now = try c.json(self.dir, "host.json", 64 * 1024);
        if (!common.equal(now, self.host)) return error.PrivateHostChanged;
        const next = try self.host.read(u31, "next");
        if (next == std.math.maxInt(u31)) return error.SequenceLimit;
        const session = try self.host.str("session");
        var nonce: [16]u8 = undefined;
        try c.io.randomSecure(&nonce);
        const token = std.fmt.bytesToHex(nonce, .lower);
        var q = try out.node(c.a, fields);
        try out.extend(c.a, &q, .{ .schema = 1, .session = session, .token = &token, .seq = next });
        try self.publish(c, q, &token);
        self.pending = true;
        errdefer if (self.pending) std.log.err("Private command {s} #{d} unresolved. Inspect response.json and host.json before reattaching", .{ tryOp(q), next });
        const deadline = c.now() + 30 * std.time.ns_per_s;
        // Give the host a poll before probing. On Windows, openFile handles
        // DELETE_PENDING during removal while a bare access probe can fail.
        while (true) {
            try c.wait(5);
            const file = self.dir.openFile(c.io, "request.json", .{}) catch |err| switch (err) {
                error.FileNotFound => break,
                else => return err,
            };
            file.close(c.io);
            if (c.now() >= deadline) return error.HostTimeout;
        }
        const response = try c.json(self.dir, "response.json", 64 * 1024 * 1024);
        if (!response.get("token").is(&token) or !response.get("session").is(session) or try response.read(u31, "next") != next + 1) return error.MismatchedAcknowledgement;
        if (response.has("error")) {
            std.log.err("Private host rejected {s} #{d}: {s}", .{ tryOp(q), next, response.str("error") catch "invalid response" });
            return hostError(response.str("error") catch "");
        }
        const result = try response.need("result");
        (try out.field(&self.host, "next")).v = .{ .integer = next + 1 };
        self.pending = false;
        return result;
    }
    fn tryOp(q: Node) Text {
        return q.str("op") catch "?";
    }
};
