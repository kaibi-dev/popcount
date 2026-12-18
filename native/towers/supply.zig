//! Target suppliers for point, pointer and track-based attacks.
const std = @import("std");
const specs = @import("../catalog/types/supply.zig");
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const Vec = track.Vec;
const Point = @import("../bloons/bloon.zig").Point;
const World = @import("../sim/world.zig").World;
pub const Pointer = specs.Pointer;

// RotateToPointer.Process chooses smooth time from angular error / rate.
pub fn follow(self: *Pointer, world: *const World, w: model.Weapon, a: *const model.Attack) ?Point {
    const p = (if (w.mode == .Normal) world.data.pointer else self.point) orelse return null;
    // RotateToPointer.Process (110b270) keeps the old heading when
    // the input manager has no active cursor. A lock overrides it.
    if (w.mode == .Normal and !world.cursor_active) return .{ .pos = p, .rotation = self.angle };
    self.point = p;
    const dir = Vec{ .x = p.x - w.pos.x, .y = p.y + a.value(.aim_height) / track.camera - w.pos.y };
    // SmoothDampAngle (125fa80) repeats into [0,360] before
    // choosing the short arc. RoundAngle uses a signed remainder
    // instead when measuring the time constant (110b270).
    const raw = dir.rotation() - self.angle;
    const delta = Pointer.wrap(raw);
    const arc = std.math.clamp(raw - @floor(raw / 360) * 360, 0, 360);
    const to = self.angle + if (arc > 180) arc - 360 else arc;
    const omega = 2 / @max(@as(f32, 0.0001), @abs(delta) / a.value(.turn));
    const dt: f32 = 1.0 / 60.0;
    const x = omega * dt;
    const decay = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x);
    const change = self.angle - to;
    const temp = (self.velocity + omega * change) * dt;
    self.velocity = (self.velocity - omega * temp) * decay;
    var result = to + (change + temp) * decay;
    if ((to > self.angle) == (result > to)) {
        self.velocity = 0;
        result = to;
    }
    self.angle = Pointer.wrap(result);
    return .{ .pos = p, .rotation = self.angle };
}

pub const Rules = specs.Rules;
pub const Spot = specs.Spot;

fn active(self: Spot, world: *const World) bool {
    return world.data.paths[self.path].active;
}

pub const Spots = specs.Spots;

// Placement previews often have no live World yet. Keep the midpoint and
// radius tests identical for those previews and the projectile launchers.
pub const Segments = struct {
    paths: []const track.Path,
    caches: []const track.Cache,
    origin: Vec,
    reach: f32,
    margin: f32 = 2,
    path: u32 = 0,
    start: f32 = 0,

    pub fn next(self: *Segments) ?Spot {
        const radius = @as(f64, self.reach) + self.margin;
        while (self.path < self.paths.len) {
            const path = self.paths[self.path];
            const cache = self.caches[self.path];
            while (path.visible() and self.start < path.length) {
                const middle = (self.start + @min(self.start + 7, path.length)) * 0.5;
                self.start += 7;
                const pos = if (cache.count > 0) cache.sample(middle) else path.point(cache, middle);
                const x = @as(f64, pos.x) - self.origin.x;
                const y = @as(f64, pos.y) - self.origin.y;
                if (x * x + y * y > radius * radius) continue;
                if (path.effects.len != 0) {
                    const effect = path.effect(middle);
                    if ((path.targetable.len == 0 and effect.no_target) or (effect.immune and effect.moab_immune)) continue;
                }
                if (path.targetable.len != 0 and !path.targetable[@as(usize, @intFromFloat((self.start - 7) / 7))]) continue;
                // PathSegment..ctor (12ac690) adds two to the sampled Z.
                // ToVector3 (12ac650) retains that height even with XY scatter.
                return .{ .path = self.path, .center = middle, .pos = pos, .height = cache.height(middle) + 2 };
            }
            self.path += 1;
            self.start = 0;
        }
        return null;
    }

    pub fn visible(self: *Segments, world: *const World, height: ?f32) ?Spot {
        while (self.next()) |q| {
            if (height) |z| if (!world.data.terrain.clear(self.origin, z, q.pos)) continue;
            return q;
        }
        return null;
    }
};

pub fn segments(world: *const World, out: *Spots, origin: Vec, reach: f32, height: ?f32) !void {
    out.clearRetainingCapacity();
    var list = Segments{ .paths = world.data.paths, .caches = world.caches, .origin = origin, .reach = reach };
    while (list.visible(world, height)) |q| try out.append(world.alloc, q);
}

pub fn hasSegment(world: *const World, origin: Vec, reach: f32, height: ?f32) bool {
    var list = Segments{ .paths = world.data.paths, .caches = world.caches, .origin = origin, .reach = reach };
    return list.visible(world, height) != null;
}

const Distance = struct {
    origin: Vec,
    spots: []const Spot,

    fn less(self: Distance, left: u32, right: u32) bool {
        return self.spots[left].pos.sub(self.origin).len2() < self.spots[right].pos.sub(self.origin).len2();
    }
};

pub const State = specs.State;

fn clipToMap(spots: *Spots) void {
    var kept: usize = 0;
    for (spots.items) |spot| {
        if (@abs(spot.pos.x) > 150 or @abs(spot.pos.y) > 116) continue;
        spots.items[kept] = spot;
        kept += 1;
    }
    spots.items.len = kept;
}

// ActivateAttack.Initialise (112a410) attaches even inactive attacks.
// TrackTargetSupplier.Process (11347d0) shuffles their points on the
// first process pass, after the previously registered main weapon.
pub const AbilityTrack = struct {
    spec: ?*const @import("../catalog/types/powers.zig").Attack,
    index: usize,
    order: []u32,
    shuffled: bool = false,
    next: u32 = 0,

    pub fn create(alloc: std.mem.Allocator, world: *World, spec: *const @import("../catalog/types/powers.zig").Attack, index: usize, pos: Vec, height: f32) !AbilityTrack {
        const a = world.attack(spec.group[index].attack);
        const order = try pointOrder(alloc, world, pos, a.reach, if (a.through) null else height + a.eject[2]);
        return .{ .spec = spec, .index = index, .order = order };
    }

    fn pointOrder(alloc: std.mem.Allocator, world: *World, pos: Vec, reach: f32, height: ?f32) ![]u32 {
        const spots = &world.scatter;
        try segments(world, spots, pos, reach, height);
        clipToMap(spots);
        const order = try alloc.alloc(u32, spots.items.len);
        for (order, 0..) |*v, i| v.* = @intCast(i);
        @import("../core/stable_sort.zig").sort(u32, order, Distance{ .origin = pos, .spots = spots.items }, Distance.less);
        return order;
    }

    // Sacrificial Totem retains its track supplier even while inactive.
    // Its placement effect has no live attack to rebind to this order.
    pub fn totem(alloc: std.mem.Allocator, world: *World, pos: Vec, reach: f32) !AbilityTrack {
        return .{ .spec = null, .index = 0, .order = try pointOrder(alloc, world, pos, reach, null) };
    }

    pub fn roundSet(self: *AbilityTrack, world: *World, pos: Vec, height: f32) !void {
        const spec = self.spec orelse return;
        const attack = world.attack(spec.group[self.index].attack);
        const rule = attack.get(.supply) orelse return;
        if (!rule.active) return;
        // OnRoundSet (10db570) rebuilds the stable distance order.
        // An initial Process still has its own pending shuffle.
        const order = try pointOrder(world.alloc, world, pos, attack.reach, if (attack.through) null else height + attack.eject[2]);
        shuffleOrder(world, order);
        if (self.shuffled) {
            if (order.len != self.order.len) return error.InvalidTrackState;
            @memcpy(self.order, order);
        }
    }

    pub fn process(self: *AbilityTrack, world: *World) void {
        if (self.shuffled) return;
        shuffleOrder(world, self.order);
        self.shuffled = true;
    }
};

fn shuffleOrder(world: *World, order: anytype) void {
    for (order, 0..) |*item, i| {
        const j = world.rng.between(@intCast(i), @intCast(order.len));
        std.mem.swap(@TypeOf(item.*), item, &order[j]);
    }
}

fn init(self: *State, world: *World, spots: *Spots, w: model.Weapon, a: *const model.Attack, shuffle: bool) !void {
    try segments(world, spots, w.pos, a.reach, if (a.through) null else w.height + a.eject[2]);
    // GetVisibleInRangePathSegments.MoveNext (10e9f10) also checks
    // Map.IsPointOnMap (129bc30), excluding entry and exit extensions.
    if (w.activation != null) clipToMap(spots);
    const count: u32 = @intCast(spots.items.len);
    if (self.order) |order| {
        if (order.len != count) return error.InvalidTrackState;
        for (order) |slot| if (slot >= count) return error.InvalidTrackState;
        return;
    }
    const order = try world.alloc.alloc(u32, count);
    for (order, 0..) |*v, i| v.* = @intCast(i);
    if (world.events) |buf| {
        for (spots.items, 0..) |spot, i| buf.record(.{ .kind = .shuffle, .owner = w.owner, .draws = world.rng.draws, .process = i, .x = spot.pos.x, .y = spot.pos.y });
    }
    if (shuffle) {
        // Attack.SetVisiblePathSegments (10d8ca0) aliases Random
        // to Close. ShuffleInPlace (1c2cb10) consumes that stable
        // distance order, one draw for every point including the last.
        @import("../core/stable_sort.zig").sort(u32, order, Distance{ .origin = w.pos, .spots = spots.items }, Distance.less);
        shuffleOrder(world, order);
    }
    self.order = order;
}

fn closest(spots: []const Spot, pos: Vec) ?Spot {
    var best: f32 = std.math.inf(f32);
    var result: ?Spot = null;
    for (spots) |s| {
        const d = pos.sub(s.pos).len2();
        if (d >= best) continue;
        best = d;
        result = s;
    }
    return result;
}

fn priority(self: *State, world: *const World, spots: []const Spot, smart: bool) ?Spot {
    var result: ?Spot = null;
    var best: f32 = std.math.inf(f32);
    for (world.bloons.items) |b| {
        if (b.hp == 0) continue;
        const path = world.data.paths[b.path];
        const left = path.remaining(b.distance);
        if (!path.active or left >= best) continue;
        for (spots) |spot| {
            if (spot.path != b.path) continue;
            if (!smart and spot.center + 3.5 < b.distance) continue;
            result = spot;
            best = left;
            if (!smart) break;
        }
    }
    if (result) |s| return s;
    var prev: u32 = model.none;
    var paths: u32 = 0;
    for (spots) |s| {
        if (s.path == prev or !active(s, world)) continue;
        paths += 1;
        prev = s.path;
    }
    if (paths == 0) return null;
    self.lane = (self.lane +| 1) % paths;
    prev = model.none;
    var index: u32 = 0;
    for (spots) |s| {
        if (!active(s, world)) continue;
        if (s.path != prev) {
            prev = s.path;
            index += 1;
        }
        if (index != self.lane + 1) continue;
        result = s;
        if (!smart) break;
    }
    return result;
}

// TargetTrack.OnRoundSet (10db570) invokes GeneratePoints (1132470)
// without consuming the deferred initial generatePoints flag (11325b0).
pub fn roundSet(world: *World) !void {
    for (world.weapon_order.slots) |i| {
        const w = world.data.weapons[i];
        const a = world.attack(w.attack);
        if (w.activation != null and world.cycles[i].dispenser.order != null) continue;
        if (!a.has(.ward) and !(a.has(.supply) and a.get(.supply).?.active)) continue;
        const state = &world.cycles[i].dispenser;
        const pending = state.order == null;
        state.order = null;
        try prepare(state, world, w, a, @intCast(i));
        if (pending) state.order = null;
    }
}

// Wall of Trees has only TargetSelectedPoint. Cocktail of Fire also
// registers a TargetTrackOrDefault even when the point takes precedence.
pub fn abilitySupplier(a: *const model.Attack) bool {
    const rule = a.get(.supply) orelse return false;
    return !rule.point_only or !a.has(.trap);
}

pub fn prepare(self: *State, world: *World, w: model.Weapon, a: *const model.Attack, slot: u32) !void {
    const rule = a.get(.supply) orelse return;
    if (!rule.enabled(w.mode)) return;
    const spots = &world.spots[slot];
    if (self.reach != a.reach) self.* = .{ .reach = a.reach, .next = self.next };
    if (spots.capacity == 0 or self.order == null) {
        const shuffle = !rule.closest or supplierMode(rule, w) == .Track;
        try init(self, world, spots, w, a, shuffle);
    }
}

fn supplierMode(rule: Rules, w: model.Weapon) model.Target {
    // TargetSelectedPoint.Process (111c5b0) starts at the closest segment.
    // An ability's generic Track mode is not a user-selected priority.
    if (w.activation != null and rule.point_only) return .TargetSelectedPoint;
    return rule.targeting(w.mode);
}

fn drawOffset(rule: Rules, mode: model.Target) bool {
    return mode != .TargetSelectedPoint and (rule.offset != 0 or (mode == .Track and !rule.fallback));
}

test "zero-spread track throws draw both offsets except acid pools and selected points" {
    var rule = Rules{ .offset = 0, .active = false, .closest = false, .select = false, .point_only = false, .fallback = false };
    try std.testing.expect(drawOffset(rule, .Track));
    try std.testing.expect(!drawOffset(rule, .TargetSelectedPoint));
    rule.fallback = true;
    try std.testing.expect(!drawOffset(rule, .Track));
}

pub fn target(self: *State, world: *World, w: model.Weapon, a: *const model.Attack, slot: u32, point: ?Vec) !?Point {
    const rule = a.get(.supply).?;
    const mode = supplierMode(rule, w);
    const spots = &world.spots[slot];
    if (mode == .TargetSelectedPoint and point != null) return .{ .pos = point.?, .rotation = 0 };
    const selected: ?Spot = switch (mode) {
        .Track => blk: {
            const order = self.order.?;
            for (order) |_| {
                // 1136290 and 1136dc0 wrap currentPoint on lookup.
                // A range buff can expand the list after its last point
                // was consumed, even across a checkpoint or a reshuffle.
                if (self.next >= order.len) self.next = 0;
                const s = spots.items[order[self.next]];
                self.next += 1;
                if (!rule.active or active(s, world)) break :blk s;
            }
            break :blk null;
        },
        .CloseTrack, .TargetSelectedPoint => closest(spots.items, w.pos),
        else => priority(self, world, spots.items, mode == .SmartTrack),
    };
    const spot = selected orelse return null;
    var pos = spot.pos;
    // TargetTrack and TargetTrackOrDefault (1136dc0, 1137250) draw
    // both coordinates even at zero offset. AcidPool (1136290) does not.
    if (drawOffset(rule, mode)) {
        pos.x += world.rng.single() * rule.offset - rule.offset * 0.5;
        pos.y += world.rng.single() * rule.offset - rule.offset * 0.5;
    }
    if (world.events) |buf| buf.record(.{ .kind = .aim, .owner = w.owner, .draws = world.rng.draws, .x = pos.x, .y = pos.y });
    return .{ .pos = pos, .rotation = 0, .height = spot.height };
}

pub fn defaultPoint(world: *const World, origin: Vec, reach: f32) !Vec {
    var spots: Spots = .empty;
    try segments(world, &spots, origin, reach, null);
    const nearest = closest(spots.items, origin) orelse return origin;
    return nearest.pos;
}

// CreateProjectilesOnTrackOnExhaustFraction.Initialise (fd0300)
// generates points before the projectile receives its target. The
// path query (fcfb70) uses the origin and no attack range padding.
pub fn scatterTargets(w: *World, radius: f32) ![]const Spot {
    var list = Segments{ .paths = w.data.paths, .caches = w.caches, .origin = .{}, .reach = radius, .margin = 0 };
    const spots = &w.scatter;
    spots.clearRetainingCapacity();
    while (list.next()) |point| try spots.append(w.alloc, point);
    shuffleOrder(w, spots.items);
    return w.alloc.dupe(Spot, spots.items);
}

// The reverse spike carrier shuffles from the end.
pub fn shuffled(w: *World, pos: Vec, radius: f32) ![]const Spot {
    try segments(w, &w.scatter, pos, radius, null);
    const spots = w.scatter.items;
    var count = spots.len;
    while (count > 1) : (count -= 1) {
        const i = w.rng.between(0, @intCast(count));
        std.mem.swap(Spot, &spots[count - 1], &spots[i]);
    }
    return spots;
}
