//! Canonical BloonsAgent wire commands shared by scripts, replay and actions.
//! ID values live here and in execution tables, never in policy features.
const std = @import("std");
const sim = @import("../sim/match.zig");
const graph = @import("../catalog/catalog.zig");
const json = @import("../ingest/json.zig");
const Node = json.Node;
const Vec = @import("../core/track.zig").Vec;
const Item = @import("../powers/items.zig").Kind;
const Spell = @import("../towers/heroes/spells.zig").Kind;

pub fn controller(op: sim.Op) bool {
    // BloonsAgent Timeline.cs and Actions.cs expose this subset.
    return switch (op) {
        .merge, .pet, .focus, .marked, .deposit, .toggle, .paragon, .power, .link, .ambush => false,
        else => true,
    };
}

fn point(row: Node) !Vec {
    if ((try row.keys()).len != 2) return error.UnexpectedArguments;
    return .{ .x = try row.read(f32, "x"), .y = try row.read(f32, "y") };
}

pub const Decision = struct {
    op: sim.Op,
    tower: ?[]const u8 = null,
    x: ?f32 = null,
    y: ?f32 = null,
    id: ?i64 = null,
    path: ?u32 = null,
    previous: ?bool = null,
    target: ?i64 = null,
    points: ?[2]Vec = null,
    item: ?Item = null,
    power: ?@import("../powers/power_inventory.zig").Kind = null,
    spell: ?Spell = null,
    cashInvestment: ?u32 = null,

    // Normalise an array of one point to the wire format used for x and y.
    pub fn parse(row: Node) !Decision {
        var q = Decision{ .op = try row.read(sim.Op, "op") };
        fields: for (try row.keys()) |key| {
            if (json.eq(key, "op")) continue;
            if (!row.get(key).exists()) return error.UnexpectedArguments;
            inline for (comptime std.meta.fieldNames(Decision)) |field| {
                if (comptime std.mem.eql(u8, field, "op") or std.mem.eql(u8, field, "points")) continue;
                if (json.eq(key, field)) {
                    @field(q, field) = try row.read(@FieldType(Decision, field), field);
                    continue :fields;
                }
            }
            if (!json.eq(key, "points")) return error.UnexpectedArguments;
            if (row.has("x") or row.has("y")) return error.DuplicateTarget;
            const pts = try row.items("points");
            switch (pts.len) {
                1 => {
                    const p = try point(pts[0]);
                    q.x = p.x;
                    q.y = p.y;
                },
                2 => q.points = .{ try point(pts[0]), try point(pts[1]) },
                else => return error.InvalidPointCount,
            }
        }
        return q;
    }

    pub fn from(d: *const graph.Definition, q: sim.Action) Decision {
        const op: sim.Op = @fromBackingInt(q.op);
        var out = Decision{ .op = op };
        if (q.id >= 0) out.id = q.id;
        if (q.target >= 0) out.target = q.target;
        if (q.points == 1 or op == .place) {
            out.x = q.pos.x;
            out.y = q.pos.y;
        } else if (q.points == 2) out.points = .{ q.pos, q.second };
        switch (op) {
            .place => out.tower = d.shop[q.shop].name,
            .upgrade, .merge, .pet => out.path = q.path,
            .item => out.item = @fromBackingInt(q.path),
            .power => out.power = @fromBackingInt(q.path),
            .spell => out.spell = @fromBackingInt(q.path),
            .paragon => out.cashInvestment = if (q.path == @import("../catalog/model.zig").none) 0 else q.path,
            .target => out.previous = q.previous != 0,
            else => {},
        }
        return out;
    }

    pub fn action(q: Decision, d: *const graph.Definition) !sim.Action {
        var cmd = sim.Action{ .op = @backingInt(q.op) };
        const needs_id = switch (q.op) {
            .place, .start, .item, .spell, .cursor, .power => false,
            .collect => q.id != null,
            else => true,
        };
        const path = q.op == .upgrade or q.op == .merge or q.op == .pet;
        if ((q.op == .place) != (q.tower != null) or needs_id != (q.id != null) or
            (q.op == .power) != (q.power != null) or
            (q.op == .spell) != (q.spell != null) or (q.op == .item) != (q.item != null) or
            (q.op != .target and q.previous != null) or path != (q.path != null) or
            (q.op != .paragon and q.cashInvestment != null) or
            (q.op != .ability and q.op != .link and (q.op == .merge) != (q.target != null)) or
            (q.x == null) != (q.y == null) or (q.x != null and q.points != null)) return error.UnexpectedArguments;
        if (q.id) |id| cmd.id = try identifier(id);
        if (q.target) |target| cmd.target = try identifier(target);
        if (q.path) |p| {
            if (p >= 3) return error.InvalidPath;
            cmd.path = p;
        }
        if (q.x) |x| {
            cmd.pos = .{ .x = x, .y = q.y.? };
            cmd.points = 1;
        } else if (q.points) |points| {
            cmd.pos = points[0];
            cmd.second = points[1];
            cmd.points = 2;
        }
        switch (q.op) {
            .cursor, .place, .pet, .item => if (cmd.points != 1) return error.InvalidPointCount,
            .aim => if (cmd.points == 0) return error.InvalidPointCount,
            .ability => {},
            .power => if (cmd.points != @intFromBool(q.power.?.targeted())) return error.InvalidPointCount,
            .ambush => if (cmd.points > 1) return error.InvalidPointCount,
            else => if (cmd.points != 0) return error.UnexpectedArguments,
        }
        if (!std.math.isFinite(cmd.pos.x) or !std.math.isFinite(cmd.pos.y) or
            !std.math.isFinite(cmd.second.x) or !std.math.isFinite(cmd.second.y)) return error.InvalidPoint;
        switch (q.op) {
            .target => cmd.previous = @intFromBool(q.previous orelse false),
            .place => {
                for (d.shop, 0..) |*item, i| {
                    if (std.mem.eql(u8, item.name, q.tower.?)) {
                        cmd.shop = @intCast(i);
                        break;
                    }
                } else return error.UnknownShop;
            },
            .item => cmd.path = @backingInt(q.item.?),
            .power => cmd.path = @backingInt(q.power.?),
            .spell => cmd.path = q.spell.?.index(),
            .paragon => {
                cmd.path = q.cashInvestment orelse 0;
                if (cmd.path == @import("../catalog/model.zig").none) return error.InvalidInvestment;
            },
            else => {},
        }
        return cmd;
    }

    fn identifier(id: i64) !i64 {
        if (id < 0 or id > 0xffffffff) return error.InvalidId;
        return id;
    }
};

pub fn choices(m: *sim.Match, all: bool) ![]const u8 {
    const v = try @import("decisions.zig").View.read(m);
    const a = m.output.allocator();
    const list = try a.alloc(Decision, if (all) v.count else v.build_count);
    for (list, v.actions[0..list.len]) |*row, action| row.* = Decision.from(m.data(), action);
    return std.json.Stringify.valueAlloc(a, list, .{ .emit_null_optional_fields = false });
}
