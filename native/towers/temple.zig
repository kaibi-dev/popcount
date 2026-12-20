//! MonkeyTemple.StartSacrifice (1073f00) selects the highest investment
//! categories in stable encounter order. Selected groups survive crosspaths.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const match = @import("../sim/match.zig");
const variants = @import("variants.zig");
const support = @import("support.zig");
const Allocator = std.mem.Allocator;
const World = @import("../sim/world.zig").World;
pub const Rule = @import("../catalog/types/temple.zig").Rule;
pub const Spec = @import("../catalog/types/temple.zig").Spec;

pub const fleet_base = 65536;

// Simulation registers the permanent child on its first process pass.
// On a later sacrifice the existing child precedes the new attack
// mutators installed by ActOnSacrifice (106e1d0).
pub fn bindSpectre(world: *@import("../sim/world.zig").World, index: usize) void {
    const part = world.data.weapons[index];
    const cycle = &world.cycles[index];
    if (cycle.companion.born == null) {
        cycle.companion.born = graph.none;
        return;
    }
    if (cycle.companion.born.? > world.tick or cycle.child == .ready) return;
    cycle.child = .absent;
    const order = world.weapon_order.slots;
    var after_main: ?usize = null;
    for (order, 0..) |slot, k| {
        if (slot == index) {
            const at = after_main orelse return;
            if (k > at) {
                std.mem.copyBackwards(u32, order[at + 1 .. k + 1], order[at..k]);
                order[at] = @intCast(index);
            }
            return;
        }
        const other = world.data.weapons[slot];
        if (other.owner == part.owner and (other.slot == 0 or
            (other.air != graph.none and other.slot < part.slot and world.cycles[slot].companion.born != null))) after_main = k + 1;
    }
}

// The launcher emits a one-frame projectile. CreateTower.Exhausted
// (fd4f30) registers one new aircraft, whose weapon starts next frame.
pub fn registerLauncher(w: *World, owner: i64) !void {
    for (w.shots.items) |shot| {
        const parent = w.data.weapons[shot.weapon];
        if (parent.owner != owner or shot.factory_slot == graph.none or !std.mem.eql(u8, w.attack(shot.attack).attack_name, launcher_name)) continue;
        try w.shot_factory.carriers.append(w.alloc, .{ .owner = owner, .slot = parent.slot, .generation = parent.generation, .projectile = shot.factory_slot });
    }
}

pub fn launch(w: *World, index: u32) bool {
    const owner = w.data.weapons[index].owner;
    // Each spawner gates just its own squadron.
    var first: u32 = fleet_base;
    for (w.data.weapons[0..index]) |other| {
        if (other.owner == owner and std.mem.eql(u8, w.attack(other.attack).attack_name, launcher_name)) first += fleet_base;
    }
    var remaining: u32 = 0;
    for (w.data.weapons[0..w.data.firing], 0..) |part, i| {
        if (part.owner == owner and part.slot >= first and part.slot < first + fleet_base and part.air != graph.none and w.cycles[i].companion.born == graph.none) remaining += 1;
    }
    if (remaining == 0 or @import("air/carrier.zig").limited(w, index, remaining)) return false;
    for (w.data.weapons[0..w.data.firing], 0..) |part, i| {
        if (part.owner != owner or part.slot < first or part.slot >= first + fleet_base or part.air == graph.none) continue;
        const cycle = &w.cycles[i];
        if (cycle.companion.born != graph.none) continue;
        cycle.companion.born = w.tick + 1;
        cycle.ready = w.tick + 2;
        return true;
    }
    return false;
}

// Tower.Initialise (d0d6c0) resets damageDealt but preserves pops.
// The factory retires sacrificed towers and permanent children together.
fn retire(w: *World, m: *const match.Match, owner: *const match.Tower, ids: []const i64) !void {
    const process_list = @import("../sim/process.zig");
    var pops: std.ArrayList(u64) = .empty;
    for (ids) |id| {
        const t = m.tower(id).?;
        try pops.append(w.alloc, t.pops);
        if (t.phoenix) |bird| try pops.append(w.alloc, bird.pops);
    }
    var i: usize = 0;
    while (i < w.sentries.items.len) {
        const unit = w.sentries.items[i];
        const design = w.attack(unit.spawner).value(.sentries)[unit.choice];
        if (std.mem.eql(u8, design.name, "SunAvatarMini") and unit.pos.sub(owner.pos).len2() < owner.range * owner.range) {
            try pops.append(w.alloc, unit.pops);
            _ = w.sentries.orderedRemove(i);
        } else i += 1;
    }
    if (pops.items.len == 0) return;
    const group = try w.alloc.create(process_list.RetiredFighters);
    group.* = .{ .owner = owner.id, .towers = try .init(w.alloc, w.tick, pops.items), .pilots = try .init(w.alloc, w.tick, &.{}) };
    w.process_list.retired_fighters = group;
}

pub fn inheritedPops(w: *World, owner: i64) !u64 {
    const pool = w.process_list.retired_fighters orelse return 0;
    if (pool.owner != owner) return 0;
    return try pool.towers.take(w.alloc, w.tick) orelse 0;
}

// PCAT stores the aircraft and its weapons in the squadron. Rebuild
// the single-use launcher as a runtime attack in its mutator slot.
pub const launcher_name = "AttackModel_SpectreSpawner_";
pub fn launcher(m: *match.Match, interval: u32) !u32 {
    const n = m.data().setup.attacks.len;
    for (m.bank.values.items, 0..) |v, i| if (std.mem.eql(u8, v.attack_name, launcher_name) and v.period == interval) return @intCast(n + i);
    const a = m.storage.allocator();
    const index: u32 = @intCast(n + m.bank.values.items.len);
    try m.bank.keys.append(a, .{ .base = graph.none, .change = .{}, .effects = &.{} });
    errdefer _ = m.bank.keys.pop();
    try m.bank.values.append(a, .{ .attack_name = launcher_name, .weapon_name = "WeaponModel_Weapon", .projectile_name = "ProjectileModel_Projectile", .step = 0, .lifetime = 1, .damage = 0, .pierce = 1, .radius = 0, .period = interval, .reach = 0, .camo = false, .sees_camo = false, .collidable = false, .continuous = true });
    return index;
}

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

    fn priority(r: *const Rule) u8 {
        // AddBehaviorToTowerMutator.Initialise (e14770) sorts support
        // between stat modifiers and AddAttackTowerMutator (e143b0).
        if (r.modifier == .range) return 1; // RangeTowerMutator (e1e570)
        return if (r.modifier != null) 20 else if (r.support != null) 10 else 5;
    }

    // ActOnSacrifice (106e1d0) inserts each accepted mutator into
    // SortedListLite at the first equal-priority midpoint, using the
    // same half-open search as Mutable's timed mutators.
    // One AddAttack spans contiguous rules with the same cost gate.
    // Its weapons must stay in their original emission order.
    fn appendWeapons(stages: []const Stage, a: Allocator, out: *std.ArrayList(graph.Weapon)) !void {
        var groups: std.ArrayList([]const Rule) = .empty;
        defer groups.deinit(a);
        for (stages) |*s| {
            const rules = s.spec.rules;
            var i: usize = 0;
            while (i < rules.len) {
                const start = i;
                const r = &rules[i];
                i += 1;
                if (!s.accepts(r)) continue;
                if (r.weapon != null) while (i < rules.len) : (i += 1) {
                    const next = rules[i];
                    if (next.weapon == null or next.category != r.category or
                        next.minimum != r.minimum or next.maximum != r.maximum) break;
                };
                // SortMutators (1073b30) orders descending. Stat mutations
                // (e15320, e1e930) have priority 20, AddAttack (e143b0)
                // has priority 5. Binary search stops at the first equal key.
                var low: usize = 0;
                var high = groups.items.len;
                while (low < high) {
                    const mid = low + (high - low) / 2;
                    const other = groups.items[mid][0];
                    if (priority(&other) == priority(r)) {
                        low = mid;
                        break;
                    }
                    if (priority(&other) < priority(r)) high = mid else if (mid == low) {
                        low = high;
                        break;
                    } else low = mid;
                }
                try groups.insert(a, low, rules[start..i]);
            }
        }
        for (groups.items) |group| for (group) |r| {
            if (r.weapon) |w| try out.append(a, w);
            if (r.carrier) |v| {
                if (v.weapons.len == 0) return error.InvalidTemple;
                // The airborne slot marks where binding inserts the launcher.
                try out.append(a, .{ .attack = v.weapons[0].attack });
            }
        };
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
    // StartSacrifice (1073f00) compares elapsed to the zero-initialized
    // lastSacrificed. OnUpgraded (10711e0) consumes runSacrifice even on
    // this early return, so a tick-zero upgrade never collects a stage.
    last: u32 = 0,
    until: u32 = 0,
    count: u32 = 0,
    stages: [2]Stage = undefined,
    pending: bool = false,
    vengeful: bool = false,

    pub fn upgrade(self: *State, m: *match.Match, t: *const match.Tower, spec: *const Spec, ids: []i64) !usize {
        const fresh = if (m.profile(t).temple) |prev| !std.mem.eql(u8, spec.name, prev.name) else true;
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
            if (m.world) |*w| try retire(w, m, t, ids[0..n]);
            std.sort.insertion(Total, &next.totals, {}, Total.higher);
            self.stages[self.count] = next;
            self.count += 1;
            self.last = m.clock;
            if (spec.tcboo and self.count == 2 and self.stages[0].maximum() and next.maximum()) {
                self.pending = partners(m, t.shop, ids[0..n]) != null;
            }
        }
        if (fresh) self.until = self.last +| spec.delay;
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
        try Stage.appendWeapons(self.stages[0..self.count], a, &weapons);
        for (self.stages[0..self.count]) |*stage| {
            for (stage.spec.rules) |*rule| {
                if (!stage.accepts(rule)) continue;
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
pub fn process(m: *match.Match) !void {
    var i: usize = 0;
    while (i < m.towers.items.len) {
        const t = &m.towers.items[i];
        i += 1;
        if (!t.temple.pending or t.temple.until > m.clock) continue;
        t.temple.pending = false;
        t.temple.until = m.clock +| m.profile(t).temple.?.transformation;
        m.dirty = true;
        const ids = partners(m, t.shop, &.{}) orelse continue;
        const id = t.id;
        // SacrificeBatmanAndRoboCop (1072cd0) destroys the partners
        // after the ordinary sacrifice. Flush visits them in factory
        // order, independently of the order of the two DestroyTower calls.
        if (m.world) |*w| if (w.process_list.retired_fighters) |pool| {
            if (pool.owner == id) {
                var pops: std.ArrayList(u64) = .empty;
                for (m.towers.items) |*other| {
                    if (other.id == ids[0] or other.id == ids[1]) try pops.append(w.alloc, other.pops);
                }
                try pool.towers.retireMore(w.alloc, w.tick, pops.items);
            }
        };
        t.temple.vengeful = true;
        m.remove(ids[1], false);
        m.remove(ids[0], false);
        m.refresh();
        if (m.maps.events.len != 0) @import("../maps/map_events.zig").notify(m, .{ .kind = .tower, .id = id, .number = m.number });
        i = 0;
    }
}

test "sacrifice inserts whole attacks, preserving weapon order and cost bounds" {
    const spec = Spec{ .name = "Temple", .count = 3, .delay = 0, .rules = &.{
        .{ .category = 1, .minimum = 10001, .maximum = null, .weapon = .{ .attack = 1 } },
        .{ .category = 2, .minimum = 10001, .maximum = 20001, .weapon = .{ .attack = 2 } },
        .{ .category = 4, .minimum = 10001, .maximum = 30001, .weapon = .{ .attack = 3 } },
        .{ .category = 4, .minimum = 10001, .maximum = 30001, .weapon = .{ .attack = 4 } },
    } };
    var stage = Stage{ .spec = &spec };
    stage.totals[0] = .{ .category = 1, .worth = 10000 };
    stage.totals[1] = .{ .category = 2, .worth = 10001 };
    stage.totals[2] = .{ .category = 4, .worth = 30000 };
    var weapons: std.ArrayList(graph.Weapon) = .empty;
    defer weapons.deinit(std.testing.allocator);
    try Stage.appendWeapons(&.{stage}, std.testing.allocator, &weapons);
    try std.testing.expectEqual(3, weapons.items.len);
    for (weapons.items, [_]u32{ 3, 4, 2 }) |w, id| try std.testing.expectEqual(id, w.attack);
    weapons.clearRetainingCapacity();
    stage.totals[1].worth = 20001;
    stage.totals[2].worth = 30001;
    try Stage.appendWeapons(&.{stage}, std.testing.allocator, &weapons);
    try std.testing.expectEqual(0, weapons.items.len);
}

// The summoned tower sees its parent's support aura. Sacrifice
// modifiers already ran before AddAttack, so do not apply them again.
pub fn childEffects(m: *const match.Match, t: *const match.Tower, effects: *variants.Effects) !f32 {
    if (t.camo) try effects.add(.visibility, 1);
    var range: f32 = 0;
    for (m.profile(t).support.buffs) |buff| switch (buff.kind) {
        .range => range += buff.value,
        .rate, .damage, .pierce => try effects.add(buff.kind, buff.value),
        else => {},
    };
    return range;
}
