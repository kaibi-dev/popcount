//! Bounded JSON and file operations shared by the optional adapters.
const std = @import("std");
const Io = std.Io;
const src = @import("../assets/source.zig");
pub const eq = src.eq;
pub const Text = src.Text;
pub const out = @import("../assets/output.zig");
pub const Node = out.Node;
pub const Allocator = std.mem.Allocator;
pub const digest = @import("../ingest/digest.zig").digest;
pub const cwd = Io.Dir.cwd;
pub const Context = struct {
    a: Allocator,
    io: Io,
    w: *Io.Writer,
    env: *std.process.Environ.Map,

    pub fn read(c: Context, dir: Io.Dir, path: Text, limit: usize) !Text {
        errdefer std.log.err("Could not read {s}", .{path});
        return src.bom(try dir.readFileAlloc(c.io, path, c.a, .limited(limit)));
    }
    pub fn file(c: Context, path: Text) !Node {
        return c.json(cwd(), path, 128 * 1024 * 1024);
    }
    pub fn json(c: Context, dir: Io.Dir, path: Text, limit: usize) !Node {
        return Node.parse(c.a, try c.read(dir, path, limit));
    }
    pub fn line(c: Context, value: anytype) !void {
        if (@TypeOf(value) == Node) return @import("../ingest/digest.zig").exportJson(c.a, c.w, value);
        return @import("../offline/rollout.zig").line(c.w, value);
    }
    pub fn exists(c: Context, dir: Io.Dir, path: Text) !bool {
        dir.access(c.io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        return true;
    }
    pub fn absolute(c: Context, path: Text) !Text {
        if (std.fs.path.isAbsolute(path)) return path;
        return std.fs.path.resolveAlloc(c.a, &.{ try std.process.currentPathAlloc(c.io, c.a), path });
    }
    pub fn checkNew(c: Context, path: Text) !void {
        if (try c.exists(cwd(), path)) return error.PathAlreadyExists;
        if (std.fs.path.dirname(path)) |parent| try cwd().createDirPath(c.io, parent);
    }
    pub fn clone(c: Context, value: Node) !Node {
        var buf: Io.Writer.Allocating = .init(c.a);
        try @import("../ingest/digest.zig").exportJson(c.a, &buf.writer, value);
        return Node.parse(c.a, buf.written());
    }
    pub fn save(c: Context, path: Text, value: Node) !void {
        var buf: Io.Writer.Allocating = .init(c.a);
        defer buf.deinit();
        try @import("../ingest/digest.zig").exportJson(c.a, &buf.writer, value);
        try @import("../assets.zig").save(c.io, path, buf.written());
    }
    /// Only for outputs in an explicitly selected, reusable cache. Never
    /// replace a run, capture or command with this helper.
    pub fn replace(c: Context, dir: Io.Dir, path: Text, bytes: Text) !void {
        var nonce: [8]u8 = undefined;
        c.io.random(&nonce);
        const name = try std.fmt.allocPrint(c.a, "{s}.{x}.pending", .{ path, &nonce });
        {
            const dest = try dir.createFile(c.io, name, .{ .exclusive = true });
            errdefer dir.deleteFile(c.io, name) catch {};
            defer dest.close(c.io);
            try dest.writeStreamingAll(c.io, bytes);
        }
        errdefer dir.deleteFile(c.io, name) catch {};
        try dir.rename(name, dir, path, c.io);
    }
    pub fn now(c: Context) i96 {
        return Io.Clock.awake.now(c.io).nanoseconds;
    }
    pub fn wait(c: Context, ms: i64) !void {
        try c.io.sleep(.fromMilliseconds(ms), .awake);
    }
};

pub const Args = struct {
    list: []const Text,
    index: usize = 0,
    pub fn next(args: *Args) ?Text {
        if (args.index >= args.list.len) return null;
        args.index += 1;
        return args.list[args.index - 1];
    }
    pub fn value(args: *Args) !Text {
        const v = args.next() orelse return error.MissingArgument;
        if (src.has(v, "--") or src.trim(v).len == 0) return error.MissingArgument;
        return v;
    }
};

pub fn subset(a: Allocator, input: Node, keys: []const Text) !Node {
    var result = out.object();
    for (keys) |key| {
        if (!input.has(key)) return error.MissingField;
        try out.put(a, &result, key, input.get(key));
    }
    return result;
}
pub fn summary(a: Allocator, state: Node) !Node {
    return subset(a, state, &.{ "round", "phase", "tick", "availableCash", "lives", "shield", "towers" });
}
pub fn equal(x: Node, y: Node) bool {
    return same(x, y, 0);
}
fn same(x: Node, y: Node, depth: usize) bool {
    if (depth > 128) return false;
    const tag = std.meta.activeTag(x.v);
    const other = std.meta.activeTag(y.v);
    if (tag != other) {
        if ((tag == .integer and other == .float) or (tag == .float and other == .integer)) {
            const i = if (tag == .integer) x.v.integer else y.v.integer;
            return @abs(i) <= 1 << 53 and @as(f64, @floatFromInt(i)) == if (tag == .float) x.v.float else y.v.float;
        }
        return false;
    }
    switch (x.v) {
        .null => return true,
        .integer => |v| return v == y.v.integer,
        .float => |v| return v == y.v.float,
        .bool => |v| return v == y.v.bool,
        .string => |v| return eq(v, y.v.string),
        .number_string => |v| return eq(v, y.v.number_string),
        .array => |rows| {
            if (rows.items.len != y.v.array.items.len) return false;
            for (rows.items, y.v.array.items) |p, q| if (!same(.{ .v = p }, .{ .v = q }, depth + 1)) return false;
        },
        .object => |o| {
            if (o.count() != y.v.object.count()) return false;
            for (o.keys(), o.values()) |key, v| if (!y.has(key) or !same(.{ .v = v }, y.get(key), depth + 1)) return false;
        },
    }
    return true;
}
/// Identify the first difference without logging the entire host response.
pub fn check(label: Text, actual: Node, expected: Node) !void {
    if (equal(actual, expected)) return;
    if (actual.v == .object and expected.v == .object) {
        for (try expected.keys()) |key| {
            if (!actual.has(key) or !equal(actual.get(key), expected.get(key))) {
                std.log.err("Mismatch in {s}.{s}", .{ label, key });
                return error.EvidenceMismatch;
            }
        }
    }
    std.log.err("Mismatch in {s}", .{label});
    return error.EvidenceMismatch;
}
pub fn id(rows: Node, key: u32) !?Node {
    for (try rows.list()) |v| if (try v.read(u32, "id") == key) return v;
    return null;
}

pub fn grid(a: Allocator) !Node {
    var points = out.array(a);
    var x: i32 = -84;
    while (x <= 84) : (x += 12) {
        var y: i32 = -60;
        while (y <= 60) : (y += 12) try out.add(a, &points, .{ .x = x, .y = y });
    }
    return points;
}
