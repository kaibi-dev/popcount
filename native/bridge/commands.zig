//! Public BloonsAgent requests are a strict subset of offline commands.
//! No mod imports and no arbitrary operation names cross this boundary.
const std = @import("std");
const tools = @import("common.zig");
const out = tools.out;
const Node = tools.Node;
const Text = tools.Text;
const Allocator = tools.Allocator;
const eq = tools.eq;

pub const Op = enum { ability, target, aim, cursor, place, upgrade, sell, level, collect, remove, gizmo, item, spell, start };
pub fn decision(op: Op) bool {
    return switch (op) {
        .start, .place, .upgrade, .sell, .level, .target => true,
        else => false,
    };
}

pub fn point(p: Node) !void {
    if (@abs(try p.read(f64, "x")) > 220 or @abs(try p.read(f64, "y")) > 160) return error.InvalidPoint;
}

fn name(q: Node, key: Text) !void {
    if (@import("../assets/source.zig").trim(try q.str(key)).len == 0) return error.EmptyName;
}

pub fn immediate(a: Allocator, src: Node) !Node {
    const op = try src.read(Op, "op");
    var q = src;
    if (op == .target and !q.has("previous")) {
        q = try out.copy(a, src);
        try out.put(a, &q, "previous", false);
    }
    const fields: []const Text = switch (op) {
        .start => &.{},
        .level, .sell, .remove, .gizmo, .collect => &.{"id"},
        .target => &.{ "id", "previous" },
        .place => &.{ "tower", "x", "y" },
        .upgrade => &.{ "id", "path" },
        .spell => &.{"spell"},
        .item => &.{ "item", "x", "y" },
        .cursor => &.{ "x", "y" },
        .aim => &.{ "id", "points", "x", "y" },
        .ability => &.{ "id", "target", "points", "x", "y" },
    };
    for (try q.keys()) |key| {
        if (eq(key, "op")) continue;
        for (fields) |field| {
            if (eq(key, field)) break;
        } else return error.UnexpectedArguments;
    }
    switch (op) {
        .sell, .upgrade, .level, .target, .gizmo, .remove, .ability, .aim => _ = try q.read(u32, "id"),
        .collect => if (q.has("id")) {
            _ = try q.read(u32, "id");
        },
        else => {},
    }
    switch (op) {
        .place => {
            try name(q, "tower");
            try point(q);
        },
        .upgrade => if (try q.read(u32, "path") >= 3) return error.InvalidPath,
        .target => _ = try q.read(bool, "previous"),
        .spell => try name(q, "spell"),
        .cursor => try point(q),
        .item => {
            try name(q, "item");
            try point(q);
        },
        .aim, .ability => {
            if (q.has("target")) _ = try q.read(u32, "target");
            if (q.has("points")) {
                if (q.has("x") or q.has("y")) return error.DuplicateTarget;
                const points = try q.items("points");
                if (points.len == 0 or points.len > 8) return error.InvalidPointCount;
                for (points) |p| {
                    if ((try p.keys()).len != 2) return error.InvalidPoint;
                    try point(p);
                }
            } else if (op == .aim or q.has("x") or q.has("y")) try point(q);
        },
        else => {},
    }
    return q;
}

pub const Timed = struct {
    action: Node,
    round: u32 = 0,
    frame: u32 = 0,
    delay: u32 = 0,
    timeout: u32 = 600,
    cash: u32 = 0,
    bloon: ?Text = null,
    wait_ready: bool = true,

    pub fn ready(self: Timed, s: Node, bases: Node) !bool {
        if (try s.read(f64, "availableCash") < @as(f64, @floatFromInt(self.cash))) return false;
        if (self.bloon) |key| {
            for (try s.get("bloons").keys()) |bloon| {
                if (eq(bloon, key) or bases.get(bloon).is(key)) break;
            } else return false;
        }
        if (!self.wait_ready or !self.action.get("op").is("ability")) return true;
        const row = try tools.id(s.get("abilities"), try self.action.read(u32, "id")) orelse return error.UnknownAbility;
        return row.read(bool, "usable");
    }
};

pub const Plan = struct {
    steps: []const Timed,
    commands: Node,

    pub fn parse(a: Allocator, rows: Node, first: u32) !Plan {
        const list = try rows.list();
        if (list.len == 0 or list.len > 128) return error.InvalidPlanLength;
        const steps = try a.alloc(Timed, list.len);
        var commands = out.array(a);
        var last = first;
        for (list, steps, 0..) |row, *s, i| {
            errdefer std.log.err("Invalid step {d}", .{i});
            var q = try out.copy(a, row);
            s.* = .{ .action = .{} };
            inline for (comptime std.meta.fieldNames(Timed)) |key| {
                if (comptime eq(key, "action")) continue;
                if (row.has(key)) {
                    @field(s, key) = try row.read(@FieldType(Timed, key), key);
                    out.remove(&q, key);
                }
            }
            s.action = try immediate(a, q);
            if (row.has("wait_ready") and !q.get("op").is("ability")) return error.InvalidAbilityGate;
            if (s.round > 10000 or s.frame > 360000 or s.delay > 360000 or s.timeout > 360000 or s.cash > 100000000) return error.InvalidTiming;
            if (row.has("round") and (s.round < last or s.round == 0)) return error.InvalidRoundOrder;
            if (s.frame != 0 and (s.round == 0 or q.get("op").is("start"))) return error.InvalidFrame;
            if (s.round > 0) last = s.round;
            var checked = try out.copy(a, row);
            try out.update(a, &checked, s.action);
            try out.add(a, &commands, checked);
        }
        return .{ .steps = steps, .commands = commands };
    }
};
pub fn sequence(a: Allocator, rows: Node, idle: bool) ![]const Node {
    const list = try rows.list();
    if (list.len == 0 or list.len > 10_000) return error.InvalidActionCount;
    const result = try a.alloc(Node, list.len);
    for (list, result) |q, *r| {
        r.* = try immediate(a, q);
        if (idle and !decision(try r.read(Op, "op"))) return error.UnexpectedAction;
    }
    return result;
}
