//! Fast path for compact observer JSONL. Fall back to the full parser for
//! other field orders, escapes, extended precision and older observer schemas.
const std = @import("std");
const Text = []const u8;
const Allocator = std.mem.Allocator;

pub const Kind = enum { start, frame, fire, end, victory, defeat };
pub const Child = struct {
    id: u32,
    parent: u32,
    model: Text,
    x: f32,
    y: f32,
    damageDealt: u64,
    pops: u64,
};
// Match the observer's compact actor arrays without tokenizing every field
// name. Only accept this exact JSON subset. The normal parser handles older
// layouts, escapes, unknown fields and all syntax/type errors.
const Compact = struct {
    rest: Text,

    inline fn take(c: *Compact, comptime literal: Text) bool {
        if (c.rest.len < literal.len) return false;
        // Avoid a general slice comparison at every scalar on the dev backend.
        const width = if (literal.len >= 8) 8 else if (literal.len >= 4) 4 else 1;
        const Word = if (width == 8) u64 else if (width == 4) u32 else u8;
        if (@as(Word, @bitCast(c.rest[0..width].*)) != @as(Word, @bitCast(literal[0..width].*))) return false;
        if (literal.len > width) {
            const tail = literal.len - width;
            if (@as(Word, @bitCast(c.rest[tail..][0..width].*)) != @as(Word, @bitCast(literal[tail..][0..width].*))) return false;
            if (literal.len > 2 * width and !std.mem.eql(u8, c.rest[width..tail], literal[width..tail])) return false;
        }
        c.rest = c.rest[literal.len..];
        return true;
    }

    fn string(c: *Compact) ?Text {
        if (!c.take("\"")) return null;
        const input = c.rest;
        var i: usize = 0;
        const V = @Vector(16, u8);
        while (i + 16 <= input.len) : (i += 16) {
            const v: V = input[i..][0..16].*;
            const mask = @as(u16, @bitCast(v == @as(V, @splat('"')))) |
                @as(u16, @bitCast(v == @as(V, @splat('\\')))) |
                @as(u16, @bitCast(v < @as(V, @splat(0x20)))) |
                @as(u16, @bitCast(v >= @as(V, @splat(0x80))));
            if (mask != 0) {
                i += @ctz(mask);
                break;
            }
        }
        while (i < input.len) : (i += 1) {
            const ch = input[i];
            if (ch == '"') {
                c.rest = input[i + 1 ..];
                return input[0..i];
            }
            if (ch == '\\' or ch < 0x20 or ch >= 0x80) return null;
        }
        return null;
    }

    const powers = [_]f64{ 1, 10, 100, 1000, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15 };

    fn value(c: *Compact, comptime T: type) ?T {
        if (T == Text) return c.string();
        const input = c.rest;
        if (input.len == 0) return null;
        const neg = input[0] == '-';
        var i: usize = @intFromBool(neg);
        if (i == input.len or !std.ascii.isDigit(input[i])) return null;
        var n: u64 = input[i] - '0';
        i += 1;
        if (n != 0) {
            while (i < input.len and std.ascii.isDigit(input[i])) : (i += 1) {
                if (i >= 18) return null;
                n = n * 10 + (input[i] - '0');
            }
        }
        if (@typeInfo(T) == .int) {
            if (neg and @typeInfo(T).int.signedness == .unsigned) return null;
            c.rest = input[i..];
            const v: i64 = @intCast(n);
            return std.math.cast(T, if (neg) -v else v);
        }
        var places: usize = 0;
        if (i < input.len and input[i] == '.') {
            i += 1;
            const start = i;
            while (i < input.len and std.ascii.isDigit(input[i])) : (i += 1) {
                if (i >= 19) return null;
                n = n * 10 + (input[i] - '0');
            }
            places = i - start;
            if (places == 0) return null;
        }
        c.rest = input[i..];
        if (i < input.len and (input[i] == 'e' or input[i] == 'E')) {
            i += 1;
            if (i < input.len and (input[i] == '-' or input[i] == '+')) i += 1;
            const start = i;
            while (i < input.len and std.ascii.isDigit(input[i])) i += 1;
            if (i == start) return null;
            c.rest = input[i..];
            return std.fmt.parseFloat(T, input[0..i]) catch null;
        }
        // Both operands are exact in f64. Division rounds once. A second
        // rounding to f32 can only go wrong at an exact f32 midpoint. All
        // nonzero values in this fast range are normal in both formats.
        if (n <= 1 << 53 and places < powers.len) {
            const magnitude = @as(f64, @floatFromInt(n)) / powers[places];
            const bits: u64 = @bitCast(magnitude);
            if (T == f64 or bits & 0x1fffffff != 0x10000000)
                return @floatCast(if (neg) -magnitude else magnitude);
        }
        return std.fmt.parseFloat(T, input[0..i]) catch null;
    }

    fn event(c: *Compact, a: Allocator) !?Event {
        if (!c.take("{\"kind\":")) return null;
        const kind = std.meta.stringToEnum(Kind, c.string() orelse return null) orelse return null;
        if (!c.take(",\"round\":")) return null;
        const round = c.value(u32) orelse return null;
        if (!c.take(",\"tick\":")) return null;
        var e = Event{ .kind = kind, .round = round, .tick = c.value(u32) orelse return null };
        inline for (.{ "tower", "parent", "name", "RateFrames", "animationOffsetFrames", "lastEmission", "animationStartedAt", "syncedNext", "lives", "shield", "cash", "frame" }) |key| {
            if (c.take(",\"" ++ key ++ "\":")) {
                const Scalar = @typeInfo(@TypeOf(@field(e, key))).optional.child;
                @field(e, key) = c.value(Scalar) orelse return null;
            }
        }
        if (c.take(",\"bloons\":")) e.bloons = .{ .items = try c.array(RecordedBloon, a) orelse return null };
        if (c.take(",\"shots\":")) e.shots = .{ .items = try c.array(RecordedShot, a) orelse return null };
        if (c.take(",\"children\":")) e.children = try c.array(Child, a) orelse return null;
        if (!c.take("}")) return null;
        if (c.rest.len != 0 and !std.mem.eql(u8, c.rest, "\n") and !std.mem.eql(u8, c.rest, "\r\n")) return null;
        return e;
    }

    fn array(c: *Compact, comptime T: type, a: Allocator) !?[]const T {
        if (!c.take("[")) return null;
        var items: std.ArrayList(T) = .empty;
        if (c.take("]")) return &.{};
        // Most compact rows are about 100 bytes. An estimate only affects
        // allocation; append still grows for short rows.
        try items.ensureTotalCapacityPrecise(a, @min(c.rest.len / 100, 1024));
        while (true) {
            var row: T = undefined;
            inline for (@typeInfo(T).@"struct".field_names, 0..) |key, i| {
                const prefix = if (i == 0) "{\"" else ",\"";
                const Field = @TypeOf(@field(row, key));
                const Scalar = if (@typeInfo(Field) == .optional) @typeInfo(Field).optional.child else Field;
                if (c.take(prefix ++ key ++ "\":")) {
                    @field(row, key) = c.value(Scalar) orelse return null;
                } else if (comptime std.mem.eql(u8, key, "z")) {
                    row.z = null;
                } else return null;
            }
            if (!c.take("}")) return null;
            try items.append(a, row);
            if (c.take("]")) return items.items;
            if (!c.take(",")) return null;
        }
    }
};

fn ActorList(comptime T: type) type {
    return struct {
        items: []const T,

        pub fn jsonParse(a: Allocator, scanner: *std.json.Scanner, options: std.json.ParseOptions) !@This() {
            // Optional fields have already peeked the next token. Advance
            // only on a complete match, letting Scanner handle both brackets
            // so its nesting stack and surrounding object state stay intact.
            var compact = Compact{ .rest = scanner.input[scanner.cursor..] };
            if (try compact.array(T, a)) |items| {
                _ = try scanner.next();
                scanner.cursor = scanner.input.len - compact.rest.len - 1;
                _ = try scanner.next();
                return .{ .items = items };
            }
            return .{ .items = try std.json.innerParse([]const T, a, scanner, options) };
        }
    };
}

pub const RecordedBloon = struct { id: ?u32 = null, name: Text, hp: i64, x: f32, y: f32, z: ?f32 = null, distance: f32, path: Text, leak: f32 };
pub const RecordedShot = struct { id: ?u32 = null, tower: u32, name: Text, pierce: f32, x: f32, y: f32, z: ?f32 = null };

pub const Event = struct {
    children: ?[]const Child = null,
    parent: ?u32 = null,
    kind: Kind,
    round: u32,
    tick: u32,
    frame: ?u32 = null,
    cash: ?f64 = null,
    lives: ?f64 = null,
    shield: ?f64 = null,
    syncedNext: ?i32 = null,
    name: ?Text = null,
    tower: ?u32 = null,
    RateFrames: ?u32 = null,
    animationOffsetFrames: ?i32 = null,
    lastEmission: ?i32 = null,
    animationStartedAt: ?i32 = null,
    bloons: ?ActorList(RecordedBloon) = null,
    shots: ?ActorList(RecordedShot) = null,
};

pub fn parse(a: Allocator, data: Text) !Event {
    var compact = Compact{ .rest = data };
    return try compact.event(a) orelse try std.json.parseFromSliceLeaky(Event, a, data, .{ .ignore_unknown_fields = true });
}

test "compact decimal rounding agrees bit for bit with parseFloat" {
    var buf: [64]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(345);
    const random = prng.random();
    inline for (.{ f32, f64 }) |T| {
        const Bits = if (T == f32) u32 else u64;
        for (0..12000) |i| {
            const decimal = try std.fmt.bufPrint(&buf, "{s}{d}.{d}", .{ if (i % 2 == 0) "-" else "", random.uintLessThan(u32, 100000), random.int(u32) });
            var c = Compact{ .rest = decimal };
            try std.testing.expectEqual(@as(Bits, @bitCast(try std.fmt.parseFloat(T, decimal))), @as(Bits, @bitCast(c.value(T).?)));
        }
        for ([_]Text{ "-0", "-0.0", "0.000000000000001", "3.7720356", "16777217", "1.0000000596046448", "9007199254740993", "1.23E-05" }) |decimal| {
            var c = Compact{ .rest = decimal };
            try std.testing.expectEqual(@as(Bits, @bitCast(try std.fmt.parseFloat(T, decimal))), @as(Bits, @bitCast(c.value(T).?)));
        }
    }
}
