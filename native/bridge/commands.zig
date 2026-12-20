//! Public BloonsAgent requests are a strict subset of offline commands.
//! No mod imports and no arbitrary operation names cross this boundary.
const std = @import("std");
const tools = @import("common.zig");
const out = tools.out;
const Node = tools.Node;
const Text = tools.Text;
const Allocator = tools.Allocator;
const eq = tools.eq;

pub const Op = enum { ability, target, aim, cursor, place, upgrade, sell, level, collect, remove, gizmo, item, spell, start, paragon, merge, pet, power, link, ambush };
const Power = @import("../catalog/types/power_inventory.zig").Kind;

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
    } else if (op == .paragon and !q.has("cashInvestment")) {
        q = try out.copy(a, src);
        try out.put(a, &q, "cashInvestment", 0);
    }
    const fields: []const Text = switch (op) {
        .start => &.{},
        .level, .sell, .remove, .gizmo, .collect => &.{"id"},
        .target => &.{ "id", "previous" },
        .place => &.{ "tower", "x", "y" },
        .upgrade => &.{ "id", "path" },
        .paragon => &.{ "id", "cashInvestment" },
        .merge => &.{ "id", "target", "path" },
        .pet => &.{ "id", "path", "x", "y" },
        .spell => &.{"spell"},
        .item => &.{ "item", "x", "y" },
        .power => &.{ "power", "x", "y" },
        .link => &.{ "id", "target" },
        .ambush => &.{ "id", "x", "y" },
        .cursor => &.{ "x", "y" },
        .aim => &.{ "id", "points", "x", "y" },
        .ability => &.{ "id", "tower", "name", "target", "points", "x", "y" },
    };
    for (try q.keys()) |key| {
        if (eq(key, "op")) continue;
        for (fields) |field| {
            if (eq(key, field)) break;
        } else return error.UnexpectedArguments;
    }
    switch (op) {
        .sell, .upgrade, .level, .target, .gizmo, .remove, .aim, .paragon, .merge, .pet, .link, .ambush => _ = try q.read(u32, "id"),
        .ability => {
            if (q.has("id")) {
                if (q.has("tower") or q.has("name")) return error.UnexpectedArguments;
                _ = try q.read(u32, "id");
            } else {
                _ = try q.read(u32, "tower");
                if (q.has("name")) try name(q, "name");
            }
        },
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
        .upgrade, .merge, .pet => {
            if (try q.read(u32, "path") >= 3) return error.InvalidPath;
            if (op == .merge and try q.read(u32, "target") == try q.read(u32, "id")) return error.InvalidMerge;
            if (op == .pet) try point(q);
        },
        .paragon => if (try q.read(u32, "cashInvestment") == std.math.maxInt(u32)) return error.InvalidInvestment,
        .target => _ = try q.read(bool, "previous"),
        .spell => try name(q, "spell"),
        .cursor => try point(q),
        .power => {
            // Record the native model ID and point count used by Decision.
            const key = try q.str("power");
            const kind = if (eq(key, "TimeStop")) Power.DartTime else std.meta.stringToEnum(Power, key) orelse return error.UnknownPower;
            switch (kind) {
                .BananaFarmerPro, .TechBotPrime, .PortableLakePro, .SuperMonkeyBeacon, .MonkeyBoostPro => return error.UnknownPower,
                else => {},
            }
            if (kind.targeted() or q.has("x") or q.has("y")) {
                try powerPoint(q);
                if (!kind.targeted() and (try q.read(f64, "x") != 0 or try q.read(f64, "y") != 0)) return error.InvalidPoint;
            }
            if (!eq(key, @tagName(kind)) or (!kind.targeted() and q.has("x"))) {
                q = try out.copy(a, src);
                try out.put(a, &q, "power", kind);
                out.remove(&q, "x");
                out.remove(&q, "y");
            }
        },
        .link => if (q.has("target") and try q.read(u32, "id") == try q.read(u32, "target")) return error.InvalidTechLink,
        .ambush => if (q.has("x") or q.has("y")) try powerPoint(q),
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

fn powerPoint(q: Node) !void {
    if (!q.has("x") or !q.has("y")) return error.MissingField;
    if (@abs(try q.read(f64, "x")) > 150 or @abs(try q.read(f64, "y")) > 116) return error.InvalidPoint;
}

pub fn placement(action: Node) !?Text {
    if (action.get("op").is("place")) return try action.str("tower");
    if (action.get("op").is("power") and (try action.read(Power, "power")).tower()) return try action.str("power");
    return null;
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

    pub fn parse(a: Allocator, row: Node, last: u32) !Timed {
        var q = try out.copy(a, row);
        var s = Timed{ .action = .{} };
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
        return s;
    }

    // Only these fields refer to purchases. Abilities, obstacles and gizmos
    // have their own native IDs, even when they happen to match an ordinal.
    pub fn placementFields(self: Timed) ![]const Text {
        return switch (try self.action.read(Op, "op")) {
            .ability => if (self.action.has("target")) &.{"target"} else &.{},
            .collect => if (self.action.has("id")) &.{"id"} else &.{},
            .target, .aim, .upgrade, .sell, .level, .paragon, .pet => &.{"id"},
            .merge => &.{ "id", "target" },
            .link => if (self.action.has("target")) &.{ "id", "target" } else &.{"id"},
            .ambush => &.{"id"},
            else => &.{},
        };
    }

    pub fn ready(self: Timed, s: Node, bases: Node) !bool {
        if (try s.read(f64, "availableCash") < @as(f64, @floatFromInt(self.cash))) return false;
        if (self.bloon) |key| {
            for (try s.get("bloons").keys()) |bloon| {
                if (eq(bloon, key) or bases.get(bloon).is(key)) break;
            } else return false;
        }
        if (!self.wait_ready or !self.action.get("op").is("ability")) return true;
        if (!self.action.has("id")) return true;
        const row = try tools.id(s.get("abilities"), try self.action.read(u32, "id")) orelse return error.UnknownAbility;
        return row.read(bool, "usable");
    }

    pub fn abilityTowerField(self: Timed) !bool {
        return try self.action.read(Op, "op") == .ability and self.action.has("tower");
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
            s.* = try Timed.parse(a, row, last);
            if (s.round > 0) last = s.round;
            var checked = try out.copy(a, row);
            if (s.action.get("op").is("power") and !s.action.has("x")) {
                out.remove(&checked, "x");
                out.remove(&checked, "y");
            }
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

/// In a private program the first frame/delay gate splits pre-round purchases
/// from active orders. An explicit zero selects the instant after StartRound.
/// Following orders stay in sequence until the next round.
pub fn program(a: Allocator, input: Node, first: u32, last: u32) ![]const Timed {
    for (try input.keys()) |key| {
        if (eq(key, "steps") or eq(key, "startThrough") or eq(key, "untilIdle")) continue;
        return error.UnexpectedArguments;
    }
    if (!try input.flag("untilIdle")) return error.ExpectedIdleProgram;
    const rows = try (try input.need("steps")).list();
    const end = try input.read(u32, "startThrough");
    if (end < first or end > last or end > 10000) return error.InvalidRoundOrder;
    const count = rows.len + (end - first + 1);
    if (count > 10_000) return error.InvalidActionCount;
    var orders = try std.ArrayList(Timed).initCapacity(a, count);
    const start = try out.node(a, .{ .op = "start" });
    var placed: u32 = 0;
    var next: usize = 0;
    var round = first;
    while (round <= end) : (round += 1) {
        var started = false;
        while (next < rows.len) : (next += 1) {
            const row = rows[next];
            if (try row.value(u32, "round", round) > round) break;
            var step = try Timed.parse(a, row, round);
            step.round = round;
            if (step.action.get("op").is("start")) return error.InvalidRoundProgram;
            if (!started and (row.has("frame") or row.has("delay") or row.has("bloon") or row.has("cash"))) {
                orders.appendAssumeCapacity(.{ .action = start, .round = round });
                started = true;
            }
            if (try placement(step.action) != null) placed += 1;
            for (try step.placementFields()) |field| {
                const ordinal = try step.action.read(u32, field);
                if (ordinal == 0 or ordinal > placed) return error.UnknownPlacement;
            }
            if (try step.abilityTowerField()) {
                const ordinal = try step.action.read(u32, "tower");
                if (ordinal == 0 or ordinal > placed) return error.UnknownPlacement;
            }
            orders.appendAssumeCapacity(step);
        }
        if (!started) orders.appendAssumeCapacity(.{ .action = start, .round = round });
    }
    if (next != rows.len) return error.InvalidRoundOrder;
    return orders.items;
}
