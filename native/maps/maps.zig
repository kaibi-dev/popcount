//! Per-match map state. The catalog owns immutable geometry, including
//! dormant areas. A changed map only replaces its area and blocker tables.
//! Surface indices stay stable for attack masks, deployed units and forks.
const std = @import("std");
const specs = @import("../catalog/types/maps.zig");
const sim = @import("../sim/match.zig");
const graph = @import("../catalog/catalog.zig");
const place = @import("placement.zig");
const track = @import("../core/track.zig");
const Allocator = std.mem.Allocator;
const Match = sim.Match;
const events_api = @import("map_events.zig");
const controls_api = @import("map_controls.zig");
const Vec = track.Vec;
const Text = []const u8;

pub const Buff = specs.Buff;

pub fn effects(b: Buff, out: *@import("../towers/variants.zig").Effects) !void {
    if (b.range != 0) try out.add(.range, b.range);
    if (b.pierce != 0) try out.add(.pierce, b.pierce);
    if (b.damage != 0) try out.add(.damage, b.damage);
    if (b.rate != 1) try out.add(.rate, b.rate);
    if (b.camo) try out.add(.visibility, 1);
    if (b.normal) try out.add(.damageType, 0);
}

// TowerManager.GetAreaDiscount (e20530) reads the uppermost enabled
// area under the tower. The same region provides the attack mutators.
pub fn bonus(m: *const Match, pos: Vec, shop: u32) Buff {
    const d = m.data();
    if (!d.maps.buffed) return .{};
    for (d.setup.terrain.areas, 0..) |*area, i| {
        if (!area.inside(pos)) continue;
        const b = d.maps.regions[i].buff;
        if (b.hero and d.shop[shop].category & 16 == 0) return .{};
        return b;
    }
    return .{};
}

pub const Region = specs.Region;
pub const Change = specs.Change;
pub const Regen = specs.Regen;
pub const Obstacle = specs.Obstacle;
pub const Freeze = specs.Freeze;
pub const Spec = specs.Spec;

// Path.CalcPointInfo (12aca50) calls Math.CapAngle (125dd80).
// Adding 360 to a tiny negative heading can round to exactly 360.
// Wrap it again before Bloon.SetPath (12f4c10) seeds prevRot.
fn pathAngles(a: Allocator, angles: []const f32) ![]const f32 {
    for (angles, 0..) |angle, i| {
        if (angle >= 0 or angle + 360 != 360) continue;
        const copy = try a.dupe(f32, angles);
        for (copy[i..]) |*v| {
            if (v.* < 0 and v.* + 360 == 360) v.* = 0;
        }
        return copy;
    }
    return angles;
}

test "a negative path angle rounding up to a full turn seeds zero rotation" {
    const raw = [_]f32{ -0.00000006886126, -90, 45 };
    const angles = try pathAngles(std.testing.allocator, &raw);
    defer std.testing.allocator.free(angles);
    const path = track.Path{ .length = 3, .spawn = 0, .leak = 3, .bends = &.{ 0, 1, 2 }, .angles = angles };
    try std.testing.expectEqual(0, path.heading(0));
    try std.testing.expectEqual(270, path.heading(1));
    try std.testing.expectEqual(45, path.heading(2));
    try std.testing.expect(raw[0] < 0);
}

const Mode = enum { original, hidden, converted };
const Removal = struct {
    active: bool,
    sold: bool = false,
    remaining: u32 = 0,
};

pub const State = struct {
    power: @import("map_towers.zig").State = .{},
    gizmos: @import("map_gizmos.zig").State = .{},
    fire: @import("map_fire.zig").State = .{},
    motion: @import("map_motion.zig").State = .{},
    view: ?*graph.Definition = null,
    modes: []Mode = &.{},
    sales: []Removal = &.{},
    events: []events_api.Progress = &.{},
    controls: []controls_api.State = &.{},
    paths: []track.Path = &.{},
    effects: [][]track.Effect = &.{},
    targets: [][]bool = &.{},
    reroute: bool = false,
    moab_due: u32 = std.math.maxInt(u32),
    boss_due: u32 = std.math.maxInt(u32),
    next_time: u32 = std.math.maxInt(u32),
    multiplier: f32 = 1,
    altered: bool = false,
    dark_adora: ?i64 = null,
    areas: []track.Area = &.{},
    walls: []track.Wall = &.{},
    circles: [][4]f32 = &.{},
    surfaces: []place.Surface = &.{},

    pub fn dynamic(s: *const State) bool {
        return s.altered;
    }

    fn allocate(s: *State, d: *const graph.Definition, paths: []const track.Path, a: Allocator) !void {
        s.view = try a.create(graph.Definition);
        s.view.?.* = d.*;
        const spec = &d.maps;
        var total: usize = 0;
        for (spec.regions) |r| total += r.circles.len;
        s.areas = try a.alloc(track.Area, spec.regions.len);
        s.walls = try a.alloc(track.Wall, spec.regions.len);
        s.circles = try a.alloc([4]f32, total);
        s.surfaces = try a.dupe(place.Surface, d.surfaces);
        s.paths = try a.dupe(track.Path, paths);
        for (s.paths, d.setup.paths) |*path, base| path.angles = try pathAngles(a, base.angles);
        s.view.?.setup.paths = s.paths;
        if (spec.targeting) {
            s.targets = try a.alloc([]bool, paths.len);
            for (paths, s.targets, 0..) |path, *mask, i| {
                if (path.targetable.len != 0) {
                    mask.* = try a.dupe(bool, path.targetable);
                } else {
                    mask.* = try a.alloc(bool, @intFromFloat(@ceil(path.length / 7)));
                    for (mask.*, 0..) |*enabled, j| {
                        const start: f32 = @floatFromInt(j * 7);
                        const center = (start + @min(start + 7, path.length)) * 0.5;
                        enabled.* = path.effects.len == 0 or !path.effect(center).no_target;
                    }
                }
                s.paths[i].targetable = mask.*;
            }
        }
        s.effects = try a.alloc([]track.Effect, paths.len);
        @memset(s.effects, &.{});
        for (spec.obstacles) |o| for (o.changes) |c| {
            if (s.effects[c.path].len != 0) continue;
            s.effects[c.path] = try a.dupe(track.Effect, paths[c.path].effects);
            s.paths[c.path].effects = s.effects[c.path];
        };
    }

    pub fn init(d: *const graph.Definition, a: Allocator) !State {
        const spec = &d.maps;
        if (spec.regions.len == 0) return .{};
        var s = State{};
        try s.allocate(d, d.setup.paths, a);
        if (spec.power) |q| s.power.chip = q.chip;
        s.gizmos.speed = spec.speed;
        s.fire = try @import("map_fire.zig").State.init(a, spec);
        s.motion = try @import("map_motion.zig").State.init(a, spec, null);
        s.modes = try a.alloc(Mode, spec.regions.len);
        for (s.modes, spec.regions) |*v, reg| v.* = if (reg.enabled) .original else .hidden;
        s.controls = try a.alloc(controls_api.State, spec.controls.len);
        for (s.controls, spec.controls) |*state, control| state.* = .{ .enabled = control.canUse or control.kind == .gizmo or control.kind == .projectile };
        s.events = try a.alloc(events_api.Progress, spec.events.len);
        for (s.events, spec.events) |*progress, e| progress.* = .{ .active = e.active };
        s.sales = try a.alloc(Removal, spec.obstacles.len);
        for (s.sales, spec.obstacles) |*v, o| v.* = .{ .active = o.active and !o.last };
        if (spec.motions.len != 0) s.rebuild(d);
        return s;
    }

    pub fn clone(s: *const State, d: *const graph.Definition, a: Allocator) !State {
        if (s.view == null) return .{};
        var q = s.*;
        try q.allocate(d, s.paths, a);
        q.fire = try s.fire.clone(a);
        q.motion = try @import("map_motion.zig").State.init(a, &d.maps, &s.motion);
        q.modes = try a.dupe(Mode, s.modes);
        q.sales = try a.dupe(Removal, s.sales);
        q.events = try a.dupe(events_api.Progress, s.events);
        q.controls = try a.dupe(controls_api.State, s.controls);
        if (s.altered) q.rebuild(d);
        return q;
    }

    fn rebuild(s: *State, d: *const graph.Definition) void {
        const spec = &d.maps;
        var nw: usize = 0;
        var nc: usize = 0;
        for (spec.order) |i| {
            const region = spec.regions[i];
            s.surfaces[i] = d.surfaces[i];
            if (s.modes[i] == .hidden) {
                s.areas[i] = inactive;
                continue;
            }
            s.areas[i] = s.motion.region(i, region.area);
            if (s.modes[i] == .converted) {
                s.surfaces[i] = region.replacement.?;
                s.areas[i].track = false;
                s.areas[i].ground = s.surfaces[i].land;
            }
            if (region.wall) |wall| {
                s.walls[nw] = wall;
                nw += 1;
            }
            @memcpy(s.circles[nc..][0..region.circles.len], region.circles);
            nc += region.circles.len;
        }
        s.view.?.setup.terrain = .{ .areas = s.areas, .walls = s.walls[0..nw], .circles = s.circles[0..nc] };
        s.view.?.surfaces = s.surfaces;
        s.altered = true;
    }
};

pub const inactive = specs.inactive;

pub fn regionAt(m: *const Match, t: *const sim.Tower) ?u32 {
    if (t.lifted or t.terrain.platform != null) return null;
    for (m.data().setup.terrain.areas, 0..) |*area, i| {
        const mask = @as(u64, 1) << @intCast(t.shop);
        if (m.data().surfaces[i].types & mask != 0 and area.inside(t.pos)) return @intCast(i);
    }
    return null;
}

fn available(m: *const Match, i: usize) bool {
    const state = m.maps.sales[i];
    if (!state.active or state.sold or state.remaining != 0) return false;
    const obstacle = m.data().maps.obstacles[i];
    if (obstacle.regen != null) return m.maps.modes[obstacle.regions[0]] == .original;
    if (obstacle.stacked) for (m.towers.items) |*t| {
        const region = regionAt(m, t) orelse continue;
        if (std.mem.findScalar(u32, obstacle.regions, region) != null) return false;
    };
    return true;
}

// ApplyTowerFreeze.OnTowerCreated (125a710) sets the first deadline
// relative to the placement round. OnRoundEnd (125b080) advances it
// by the configured frequency, independent of upgrades.
pub fn blocked(m: *const Match, t: *const sim.Tower) bool {
    if (t.suspended_by != null) return true;
    const q = m.data().maps.freeze orelse return false;
    if (!@import("../towers/support.zig").permits(m, t, .debuff)) return false;
    const age = m.number -| t.placed_round;
    if (age < q.period or age % q.period >= q.duration) return false;
    for (q.ignore) |id| if (std.mem.eql(u8, id, m.data().shop[t.shop].name)) return false;
    return true;
}

pub const Offer = struct { op: sim.Op, id: i64, price: f32, pos: Vec, offline_only: bool };
pub const Iterator = struct {
    m: *const Match,
    index: usize = 0,

    pub fn next(it: *Iterator) ?Offer {
        const m = it.m;
        if (m.phase != .playing) return null;
        const spec = &m.data().maps;
        while (it.index < spec.obstacles.len) {
            const i = it.index;
            it.index += 1;
            const o = spec.obstacles[i];
            const price = o.cost(m.maps.multiplier, m.number);
            if (price > m.cash or !available(m, i)) continue;
            return .{ .op = .remove, .id = o.id, .price = price, .pos = o.pos(), .offline_only = o.regen != null };
        }
        while (it.index < spec.obstacles.len + spec.controls.len) {
            const i = it.index - spec.obstacles.len;
            it.index += 1;
            const c = spec.controls[i];
            const price: f32 = @floatFromInt(controls_api.price(m, i));
            if (price > m.cash or !controls_api.available(m, i)) continue;
            return .{ .op = .gizmo, .id = c.id, .price = price, .pos = .{ .x = c.x, .y = c.y }, .offline_only = c.offlineOnly or c.kind != .gizmo };
        }
        return null;
    }
};

pub fn offers(m: *const Match) Iterator {
    return .{ .m = m };
}

const Visible = struct { id: i64, name: Text, price: f32, x: f32, y: f32, canUse: bool, remaining: u32, offlineOnly: bool };
pub fn observe(m: *const Match, a: Allocator) ![]const Visible {
    var rows: std.ArrayList(Visible) = .empty;
    for (m.data().maps.obstacles, m.maps.sales, 0..) |o, entry, i| {
        if (!entry.active or entry.sold) continue;
        try rows.append(a, .{ .id = o.id, .name = o.name, .price = o.cost(m.maps.multiplier, m.number), .x = o.position[0], .y = o.position[1], .canUse = available(m, i), .remaining = entry.remaining, .offlineOnly = o.regen != null });
    }
    return rows.items;
}

// Map.DestroyArea (1295230) checks only towers on the removed area. Re-home
// them when the revealed surface supports the same tower, otherwise sell.
pub fn change(m: *Match, id: u32, mode: Mode, force: bool) void {
    if (m.maps.modes[id] == mode) return;
    var affected: [graph.max_towers]i64 = undefined;
    var n: usize = 0;
    if (mode != .original) for (m.towers.items) |*t| {
        if (regionAt(m, t) != id) continue;
        affected[n] = t.id;
        n += 1;
    };
    m.maps.modes[id] = mode;
    m.maps.rebuild(m.baseDefinition());
    for (affected[0..n]) |tower_id| {
        const t = m.tower(tower_id) orelse continue;
        if (!force) if (m.location(t.shop, t.pos, t.id)) |loc| {
            t.terrain = loc;
            continue;
        };
        m.remove(tower_id, true);
    }
    m.dirty = true;
}

// EnablePathTargetZoneAction (12bc020) changes segment targeting,
// independently from the point's damage immunity.
pub fn targetZone(m: *Match, center: [2]f32, radius: f32, enabled: bool) void {
    const pos = Vec{ .x = center[0], .y = center[1] };
    for (m.maps.paths, m.maps.targets, m.catalog.caches) |path, mask, cache| {
        for (mask, 0..) |*target, j| {
            const start: f32 = @floatFromInt(j * 7);
            const mid = (start + @min(start + 7, path.length)) * 0.5;
            const point = if (cache.count != 0) cache.sample(mid) else path.point(cache, mid);
            if (radius < 300 and point.sub(pos).len2() >= radius * radius) continue;
            if (path.effects.len != 0) {
                const effect = path.effect(mid);
                if (effect.immune and effect.moab_immune) continue;
            }
            target.* = enabled;
        }
    }
    m.dirty = true;
}

pub fn complete(m: *Match, index: usize) void {
    const o = m.data().maps.obstacles[index];
    m.maps.sales[index] = .{ .active = false, .sold = true };
    // CustomMushroomGrottoRemoveable.OnRemoveableSold (128c240).
    for (m.data().maps.obstacles, m.maps.sales) |other, sale| {
        if (!other.last and !sale.sold) break;
    } else for (m.data().maps.obstacles, m.maps.sales) |other, *sale| {
        if (other.last and !sale.sold) sale.active = true;
    }
    for (o.regions) |id| change(m, id, if (o.destroy) .hidden else .converted, false);
    // Map.UpdatePathPointsAfterRemovingRemovable (12a0870) updates all
    // matching points and invalidates the affected target caches.
    for (o.changes) |change_point| {
        const point = &m.maps.effects[change_point.path][change_point.point];
        point.immune = false;
        point.moab_immune = false;
        if (o.resetScale) point.moab_scale = 1;
    }
    events_api.notify(m, .{ .kind = .sold, .id = o.id, .number = m.number });
    m.refresh();
}

// Map.SellRegenRemovable (129dfb0) charges even for input ID -1.
// Hide the click area before RepeatableTrigger, then retire the button.
pub fn sellRegen(m: *Match, index: usize) bool {
    const o = m.data().maps.obstacles[index];
    if (!m.maps.sales[index].active) return false;
    const cash = o.cost(m.maps.multiplier, m.number);
    if (m.cash < cash) return false;
    m.cash -= cash;
    m.dirty = true;
    change(m, o.regions[0], .hidden, false);
    events_api.notify(m, .{ .kind = .sold, .id = o.id, .number = m.number });
    if (o.regen.?.deactivate) m.maps.sales[index].active = false;
    m.refresh();
    return true;
}

// Map.SellRemoveable (129e130) charges at the beginning of a round-based
// removal. The associated polygons persist through its last active round.
pub fn apply(m: *Match, op: sim.Op, id: i64) !void {
    if (op == .gizmo) return controls_api.interact(m, id);
    if (op == .remove) for (m.data().maps.obstacles, 0..) |o, i| {
        if (o.id != id) continue;
        if (!available(m, i)) return error.UnavailableObstacle;
        if (o.regen != null) {
            if (!sellRegen(m, i)) return error.InsufficientCash;
            return;
        }
        const cash = o.cost(m.maps.multiplier, m.number);
        if (m.cash < cash) return error.InsufficientCash;
        m.cash -= cash;
        m.maps.multiplier += o.increment;
        m.dirty = true;
        if (o.rounds > 0) {
            m.maps.sales[i].remaining = o.rounds;
        } else complete(m, i);
        return;
    };
    return error.UnknownMapObject;
}

// RoundRemoveable.OnRoundEnd (12b0ea0).
pub fn finish(m: *Match) void {
    if (m.maps.events.len != 0) events_api.notify(m, .{ .kind = .after, .number = m.number });
    for (m.maps.sales, 0..) |*sale, i| {
        if (sale.remaining == 0) continue;
        sale.remaining -= 1;
        if (sale.remaining == 0) {
            m.receive(@floatFromInt(m.data().maps.obstacles[i].reward));
            complete(m, i);
        }
    }
}
