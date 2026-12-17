//! Per-match map state. The catalog owns immutable geometry, including
//! dormant areas. A changed map only replaces its area and blocker tables.
//! Surface indices stay stable for attack masks, deployed units and forks.
const std = @import("std");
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

pub const Buff = struct {
    hero: bool = false,
    range: f32 = 0,
    discount: f32 = 0,
    pierce: f32 = 0,
    damage: f32 = 0,
    rate: f32 = 1,
    camo: bool = false,
    normal: bool = false,
    xp: f32 = 1,
    cooldown: f32 = 1,

    pub fn effects(b: Buff, out: *@import("../towers/variants.zig").Effects) !void {
        if (b.range != 0) try out.add(.range, b.range);
        if (b.pierce != 0) try out.add(.pierce, b.pierce);
        if (b.damage != 0) try out.add(.damage, b.damage);
        if (b.rate != 1) try out.add(.rate, b.rate);
        if (b.camo) try out.add(.visibility, 1);
        if (b.normal) try out.add(.damageType, 0);
    }
};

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

pub const Region = struct {
    buff: Buff = .{},
    area: track.Area,
    enabled: bool,
    wall: ?track.Wall,
    circles: []const [4]f32,
    replacement: ?place.Surface = null,
};

pub const Change = struct { path: u32, point: u32 };
pub const Regen = struct { deactivate: bool, first: u32, step: u32, amount: f32 };
pub const Obstacle = struct {
    regen: ?Regen = null,
    changes: []const Change = &.{},
    resetScale: bool = false,
    last: bool = false,
    id: i64,
    name: Text,
    position: [2]f32,
    active: bool,
    price: u32,
    increases: bool,
    increment: f32,
    destroy: bool,
    stacked: bool,
    regions: []const u32,
    rounds: u32 = 0,
    reward: u32 = 0,

    // Removeable.GetCost (12b0750) rounds up to a multiple of five.
    pub fn cost(q: Obstacle, multiplier: f32, number: u32) f32 {
        const base: f32 = @floatFromInt(q.price);
        if (q.regen) |regen| {
            // LinearRoundBasedCost.CalculateCost (12a5360).
            if (number < regen.first) return base;
            const increases: f32 = @floatFromInt((number - regen.first) / regen.step + 1);
            return base + regen.amount * increases;
        }
        return @ceil((base * if (q.increases) multiplier else 1) / 5) * 5;
    }

    fn pos(q: Obstacle) Vec {
        return .{ .x = q.position[0], .y = q.position[1] };
    }
};

pub const Freeze = struct {
    period: u32,
    duration: u32,
    ignore: []const Text,
};
pub const Spec = struct {
    controls: []const controls_api.Control = &.{},
    freeze: ?Freeze = null,
    buffed: bool = false,
    targeting: bool = false,
    power: ?@import("map_towers.zig").Spec = null,
    speed: f32 = 1,
    gizmos: []const @import("map_gizmos.zig").Spec = &.{},
    shots: []const @import("map_fire.zig").Spec = &.{},
    motions: []const @import("map_motion.zig").Spec = &.{},
    regions: []const Region = &.{},
    // Wall enumeration follows hierarchy order, independently of the
    // descending-height order used for placement and tower ownership.
    order: []const u32 = &.{},
    obstacles: []const Obstacle = &.{},
    events: []const events_api.Event = &.{},

    pub fn validate(s: Spec, d: *const graph.Definition, a: Allocator) !void {
        if (s.power) |*q| try q.validate(d);
        if (s.speed <= 0 or s.speed > 1000) return error.InvalidMapSpeed;
        for (s.gizmos) |q| try q.validate(&s, d.lanes.len);
        for (s.shots) |shot| if (shot.attack >= d.setup.attacks.len) return error.InvalidMapWeapon;
        for (s.motions) |motion| try motion.validate(s.regions.len);
        if (s.freeze) |q| if (q.period == 0 or q.duration > q.period) return error.InvalidMapFreeze;
        if (s.regions.len == 0 and s.obstacles.len == 0 and s.order.len == 0 and s.events.len == 0 and s.controls.len == 0 and s.freeze == null) return;
        if (s.regions.len != d.surfaces.len or s.regions.len != s.order.len or s.regions.len > 16384 or s.obstacles.len > 256 or s.events.len > 1024) return error.InvalidMap;
        const seen = try a.alloc(bool, s.regions.len);
        defer a.free(seen);
        @memset(seen, false);
        for (s.regions) |region| {
            const b = region.buff;
            if (b.range < 0 or b.discount < 0 or b.discount > 1 or b.damage < 0 or b.pierce < 0 or b.rate <= 0 or b.xp <= 0 or b.cooldown <= 0) return error.InvalidAreaBuff;
        }
        for (s.order) |i| {
            if (i >= seen.len or seen[i]) return error.InvalidAreaOrder;
            seen[i] = true;
        }
        var ids: std.AutoHashMapUnmanaged(i64, void) = .empty;
        defer ids.deinit(a);
        if (s.controls.len > 256) return error.InvalidMapControl;
        for (s.controls) |c| if (c.id < 0 or (try ids.getOrPut(a, c.id)).found_existing) return error.InvalidMapControl;
        for (s.events) |e| try e.validate(&s, d.lanes.len);
        for (s.obstacles) |o| {
            if (o.regen) |r| if (o.regions.len != 1 or r.step == 0 or r.amount < 0) return error.InvalidObstacle;
            if (o.id < 0 or o.price > 100_000_000 or o.rounds > 10_000 or o.increment < 0 or o.increment > 10000 or
                (try ids.getOrPut(a, o.id)).found_existing) return error.InvalidObstacle;
            for (o.changes) |c| if (c.path >= d.setup.paths.len or c.point >= d.setup.paths[c.path].effects.len) return error.InvalidPathMutation;
            for (o.regions) |i| if (i >= s.regions.len or (!o.destroy and s.regions[i].replacement == null)) return error.InvalidObstacle;
        }
    }
};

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

pub const inactive = track.Area{
    .height = 0,
    .outer = .{ .bounds = .{ 1, 1, 0, 0 }, .edges = &.{} },
    .holes = &.{},
};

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

// Map.SellRemoveable (129e130) charges at the beginning of a round-based
// removal. The associated polygons persist through its last active round.
pub fn apply(m: *Match, op: sim.Op, id: i64) !void {
    if (op == .gizmo) return controls_api.interact(m, id);
    if (op == .remove) for (m.data().maps.obstacles, 0..) |o, i| {
        if (o.id != id) continue;
        if (!available(m, i)) return error.UnavailableObstacle;
        const cash = o.cost(m.maps.multiplier, m.number);
        if (m.cash < cash) return error.InsufficientCash;
        m.cash -= cash;
        m.maps.multiplier += o.increment;
        m.dirty = true;
        if (o.regen) |r| {
            // Map.SellRegenRemovable (129dfb0) disables the click area
            // before notifying RepeatableTrigger, then retires the button.
            change(m, o.regions[0], .hidden, false);
            events_api.notify(m, .{ .kind = .sold, .id = o.id, .number = m.number });
            if (r.deactivate) m.maps.sales[i].active = false;
            m.refresh();
        } else if (o.rounds > 0) {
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
