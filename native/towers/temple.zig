//! MonkeyTemple.StartSacrifice (1073f00) selects the highest investment
//! categories in stable encounter order. Selected groups survive crosspaths.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const match = @import("../sim/match.zig");
const variants = @import("variants.zig");
const support = @import("support.zig");
const Allocator = std.mem.Allocator;

pub const Rule = struct {
    category: u32,
    minimum: f32,
    maximum: ?f32,
    modifier: ?variants.Kind = null,
    value: f32 = 0,
    support: ?support.Config = null,
    cash: f32 = 0,
    weapon: ?graph.Weapon = null,
    carrier: ?graph.Squadron = null,
};

pub const Spec = struct {
    name: []const u8,
    delay: u32,
    count: u32,
    rules: []const Rule,
    tcboo: bool = false,
    transformation: u32 = 0,

    pub fn validate(spec: *const Spec, d: *const graph.Definition) !void {
        if (spec.count == 0 or spec.count > 4 or spec.rules.len > 1024) return error.InvalidTemple;
        for (spec.rules) |r| {
            if (r.weapon) |w| if (w.attack >= d.setup.attacks.len) return error.InvalidWeapon;
            if (r.support) |s| try s.validate(d.shop.len);
            if (r.carrier) |c| try c.validate(d);
            if (r.modifier) |k| switch (k) {
                .damage, .pierce, .rate, .range, .size, .speed, .wind => {},
                else => return error.InvalidTemple,
            };
        }
    }
};

const Total = struct {
    category: u32 = 0,
    worth: f32 = 0,
    fn higher(_: void, a: Total, b: Total) bool {
        return a.worth > b.worth;
    }
};

const Stage = struct {
    spec: *const Spec,
    totals: [4]Total = @splat(.{}),

    fn maximum(s: *const Stage) bool {
        for (s.totals[0..s.spec.count]) |q| if (q.worth <= 50000) return false;
        return true;
    }

    fn accepts(s: *const Stage, r: *const Rule) bool {
        for (s.totals[0..s.spec.count]) |q| {
            if (q.category != r.category) continue;
            return q.worth >= r.minimum and (r.maximum == null or q.worth < r.maximum.?);
        }
        return false;
    }
};

pub const State = struct {
    last: ?u32 = null,
    until: u32 = 0,
    count: u32 = 0,
    stages: [2]Stage = undefined,
    pending: bool = false,
    vengeful: bool = false,

    pub fn upgrade(self: *State, m: *const match.Match, t: *const match.Tower, spec: *const Spec, ids: []i64) !usize {
        const fresh = self.count == 0 or !std.mem.eql(u8, spec.name, self.stages[self.count - 1].spec.name);
        var n: usize = 0;
        if (fresh and self.last != m.clock) {
            if (self.count >= self.stages.len) return error.InvalidTemple;
            var next = Stage{ .spec = spec };
            for (m.towers.items) |*other| {
                if (other == t or t.pos.sub(other.pos).len2() >= t.range * t.range) continue;
                const category = m.profile(other).support.category;
                switch (category) {
                    1, 2, 4, 8 => {},
                    else => continue,
                }
                for (&next.totals) |*total| {
                    if (total.category != 0 and total.category != category) continue;
                    total.category = category;
                    total.worth += other.worth;
                    break;
                }
                ids[n] = other.id;
                n += 1;
            }
            std.mem.sort(Total, &next.totals, {}, Total.higher);
            self.stages[self.count] = next;
            self.count += 1;
            self.last = m.clock;
            if (spec.tcboo and self.count == 2 and self.stages[0].maximum() and next.maximum()) {
                self.pending = partners(m, t.shop, ids[0..n]) != null;
            }
        }
        if (fresh) self.until = (self.last orelse m.clock) +| spec.delay;
        return n;
    }

    // TCBOOMutator.Mutate (15847a0) adds 25 to the main attack. The other
    // attacks double both base damage and additive tag bonuses.
    pub fn transform(self: *const State, main: bool, out: *variants.Effects) !void {
        if (!self.vengeful) return;
        if (main) try out.add(.damage, 25) else try out.add(.commander, 2);
    }

    pub fn effects(self: *const State, out: *variants.Effects) !void {
        for (self.stages[0..self.count]) |*stage| {
            for (stage.spec.rules) |*rule| {
                const kind = rule.modifier orelse continue;
                if (!stage.accepts(rule)) continue;
                try out.add(switch (kind) {
                    .rate => .brewRate,
                    .range => .rangeAdd,
                    else => kind,
                }, rule.value);
            }
        }
    }

    // All nested payloads reference immutable catalog records. Rebuild just
    // these short lists in the child's own storage on fork.
    pub fn resolve(self: *const State, a: Allocator, base: *const graph.Profile) !*const graph.Profile {
        const p = try a.create(graph.Profile);
        p.* = base.*;
        var weapons: std.ArrayList(graph.Weapon) = .empty;
        var fleet: std.ArrayList(graph.Squadron) = .empty;
        var buffs: std.ArrayList(support.Buff) = .empty;
        var zones: std.ArrayList(support.Zone) = .empty;
        var discounts: std.ArrayList(support.Discount) = .empty;
        try weapons.appendSlice(a, p.weapons);
        try fleet.appendSlice(a, p.fleet);
        try buffs.appendSlice(a, p.support.buffs);
        try zones.appendSlice(a, p.support.zones);
        try discounts.appendSlice(a, p.support.discounts);
        for (self.stages[0..self.count]) |*stage| {
            for (stage.spec.rules) |*rule| {
                if (!stage.accepts(rule)) continue;
                if (rule.weapon) |w| try weapons.append(a, w);
                if (rule.carrier) |v| try fleet.append(a, v);
                if (rule.support) |cfg| {
                    try buffs.appendSlice(a, cfg.buffs);
                    try zones.appendSlice(a, cfg.zones);
                    try discounts.appendSlice(a, cfg.discounts);
                    p.round_cash += rule.cash;
                }
            }
        }
        var changes: variants.Effects = .{};
        try self.effects(&changes);
        for (changes.slice()) |v| {
            if (v.kind == .rangeAdd) p.range += v.value;
            if (v.kind == .brewRate) for (fleet.items) |*q| {
                q.interval = @intFromFloat(@max(1, @import("../catalog/model.zig").roundEven(@as(f32, @floatFromInt(q.interval)) * (1 - v.value))));
            };
        }
        p.weapons = weapons.items;
        p.fleet = fleet.items;
        p.support.buffs = buffs.items;
        p.support.zones = zones.items;
        p.support.discounts = discounts.items;
        return p;
    }
};

fn partners(m: *const match.Match, shop: u32, exclude: []const i64) ?[2]i64 {
    var middle: ?i64 = null;
    var bottom: ?i64 = null;
    for (m.towers.items) |*t| {
        if (t.shop != shop or std.mem.findScalar(i64, exclude, t.id) != null) continue;
        if (t.temple.vengeful) return null;
        if (t.tiers[1] == 5) middle = t.id;
        if (t.tiers[2] == 5) bottom = t.id;
    }
    return .{ middle orelse return null, bottom orelse return null };
}

// StartSacrifice checks that both partners survived the normal sacrifice.
// CheckTCBOO (106f120) queries the live tower list again after weapon delay.
// The second check can fail if a partner was sold during that window.
pub fn process(m: *match.Match) void {
    var i: usize = 0;
    while (i < m.towers.items.len) {
        const t = &m.towers.items[i];
        i += 1;
        if (!t.temple.pending or t.temple.until > m.clock + 1) continue;
        t.temple.pending = false;
        t.temple.until = m.clock +| 1 +| m.profile(t).temple.?.transformation;
        m.dirty = true;
        const ids = partners(m, t.shop, &.{}) orelse continue;
        const id = t.id;
        t.temple.vengeful = true;
        m.remove(ids[1], false);
        m.remove(ids[0], false);
        m.refresh();
        if (m.maps.events.len != 0) @import("../maps/map_events.zig").notify(m, .{ .kind = .tower, .id = id, .number = m.number });
        i = 0;
    }
}
