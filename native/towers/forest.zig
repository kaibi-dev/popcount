//! SpiritOfTheForest.Process grows concentric DamageOverTimeZones. Continue
//! the shared random stream for each vine added to a newly reached annulus.
const std = @import("std");
const model = @import("../catalog/model.zig");
const specs = @import("../catalog/types/forest.zig");
const Match = @import("../sim/match.zig").Match;
const Vec = @import("../core/track.zig").Vec;
pub const Area = specs.Area;
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const status = @import("../bloons/status.zig");
const Emission = @import("../combat/projectile.zig").Emission;
pub const Rupture = specs.Rupture;
pub const Setup = specs.Setup;
pub const State = specs.State;

// Zoned.BehaviorCreated (29aa960) enters an existing zone immediately.
// A sibling can already carry the source's mutator and damage clock.
pub fn enter(world: *World, b: *Bloon) !void {
    for (world.data.forests, world.forests) |setup, state| {
        if (setup.areas.len != 1) continue;
        const area = setup.areas[0];
        const center = world.data.weapons[setup.slot].pos;
        const r = @min(state.generated, area.radius);
        if (b.pos.sub(center).len2() <= r * r and !status.has(b, world, world.data.effects[area.effect].name))
            try status.attach(world, b, area.effect, setup.slot, 0);
    }
}

// Spawner.Emit (12b2220) registers fresh actors before a later
// damage task can add siblings to the locked process list.
pub fn registerSpawn(world: *World, b: *Bloon) !void {
    for (world.data.forests, world.forests) |setup, state| {
        if (setup.areas.len <= 1) continue;
        const center = world.data.weapons[setup.slot].pos;
        for (setup.areas) |area| {
            const r = @min(state.generated, area.radius);
            if (b.pos.sub(center).len2() > r * r) continue;
            try enterArea(world, b, area.effect, setup.slot);
        }
    }
}

pub fn spawn(world: *World, index: usize) !void {
    const b = &world.bloons.items[index];
    try enter(world, b);
    // At round start the spawner's first group registers before the
    // first timed pass. Later emissions join the following pass.
    // DamageOverTime.Initialise (1324130) makes immediate hits due.
    if (world.frame != 1) return;
    for (b.effects, 0..) |effect, i| {
        if (!world.data.effects[effect.spec].immediate) continue;
        for (world.data.forests) |setup| {
            if (setup.areas.len != 1 or setup.areas[0].effect != effect.spec) continue;
            const effects = try world.alloc.dupe(@TypeOf(effect), b.effects);
            effects[i].due = world.clock;
            b.effects = effects;
            return status.runTimed(world, index, effect.registration.order);
        }
    }
}

// BloonEnter (102dba0) adds another TimedMutator even when the
// inherited zone already supplies the unique behavior. These slots
// affect midpoint insertion in SortMutators (1277880) on the next
// CopyMutatorsFrom (1275fb0). Wind has the same priority (153a630).
pub fn insert(world: *World, id: u32, effect: u32) !void {
    const orders = &world.process_list.forest_order;
    if (!orders.contains(id)) try orders.put(world.alloc, id, .empty);
    const order = orders.getPtr(id).?;
    try order.insert(world.alloc, order.items.len / 2, effect);
}

pub fn remove(world: *World, id: u32, effect: u32) void {
    const order = world.process_list.forest_order.getPtr(id) orelse return;
    var n: usize = 0;
    for (order.items) |item| {
        if (item == effect) continue;
        order.items[n] = item;
        n += 1;
    }
    order.items.len = n;
}

pub fn copyOrder(world: *World, b: *Bloon, effects: []status.Active, source: u32) !usize {
    const orders = &world.process_list.forest_order;
    const src = orders.get(source) orelse return 0;
    if (orders.getPtr(b.id)) |existing| existing.clearRetainingCapacity();
    for (src.items) |item| {
        if (item == model.none) {
            if (b.wind_step == 0) continue;
        } else {
            for (effects) |e| {
                if (e.spec == item) break;
            } else continue;
        }
        try insert(world, b.id, item);
    }
    const dst = orders.get(b.id) orelse return 0;
    var n: usize = 0;
    var wind: usize = 0;
    for (dst.items) |item| {
        if (item == model.none) {
            wind = n;
            continue;
        }
        for (effects[n..]) |*effect| {
            if (effect.spec != item) continue;
            std.mem.swap(status.Active, effect, &effects[n]);
            n += 1;
            break;
        }
    }
    return wind;
}

fn member(effect: u32, id: u32) u64 {
    return @as(u64, effect) << 32 | id;
}

// Viewer.Process (28b26f0) retains both the object and its old ID
// until the next zone pass. A Factory.Flush (1eaaa50) between the
// two passes can return that same object to a new child.
pub fn retire(world: *World) !void {
    const list = &world.process_list;
    var order = world.factoryOrder();
    while (order.next()) |i| {
        const b = &world.bloons.items[i];
        if (b.hp != 0 or b.tombstone_frames != 0) continue;
        for (world.data.forests) |setup| for (setup.areas) |area| {
            if (!list.forest_members.remove(member(area.effect, b.id))) continue;
            if ((world.tick + 1) / 60 != world.factory.epoch)
                try list.forest_exits.append(world.alloc, .{ .slot = order.slot, .effect = area.effect });
        };
    }
}

fn attachArea(world: *World, b: *Bloon, effect: u32, slot: u32) !void {
    try insert(world, b.id, effect);
    if (!status.has(b, world, world.data.effects[effect].name)) try status.attach(world, b, effect, slot, 0);
}

fn enterArea(world: *World, b: *Bloon, effect: u32, slot: u32) !void {
    const seen = &world.process_list.forest_members;
    if ((try seen.getOrPut(world.alloc, member(effect, b.id))).found_existing) return;
    try attachArea(world, b, effect, slot);
    // Bloon.AddMutator (12eec30) forwards zone entry to survivors of
    // its most recent damage task. They do not become zone members.
    const split = world.process_list.splits.get(b.id) orelse return;
    for (world.bloons.items) |*child| {
        if (child.id < split.first or child.id >= split.end or child.hp == 0) continue;
        try attachArea(world, child, effect, slot);
    }
}

// DamageOverTimeZone.BloonExit (1046290) removes the mutator.
// DamageOverTime.OnDestroy (1324270) still checks its due tick.
fn leaveArea(world: *World, index: usize, effect: u32) !void {
    const b = &world.bloons.items[index];
    if (b.hp == 0) return;
    const name = world.data.effects[effect].name;
    if (!status.has(b, world, name)) return;
    const outgoing = b.*;
    remove(world, b.id, effect);
    try status.clear(world, b, &.{name});
    try status.finishRemoved(world, index, &outgoing);
}

pub fn update(self: *State, world: *World, setup: *const Setup) !void {
    try process(self, world, setup, false, null);
}

pub fn process(self: *State, world: *World, setup: *const Setup, zones_after_growth: bool, members: ?*Members) !void {
    if (setup.areas.len != 1 and world.tick < world.data.weapons[setup.slot].not_before) return;
    if (setup.areas.len > 1) world.process_list.track_splits = true;
    if (members) |ids| if (world.frame == 1) ids.clearRetainingCapacity();
    // SpikeParagonDamageZone.Process (10c3f40) grows immediately, even
    // while the factory is still completing the sacrifice.
    // Initialise (10c5a30) registers Zoned before growth. UpdatedModel
    // (10c7240 -> 1046770 -> 10463c0) destroys and re-registers each
    // zone, so it samples the new annulus on that same process pass.
    const previous_radius = self.generated;
    if (self.explosion != null) {
        self.paused += 1;
        try explode(self, world, setup);
    } else {
        // Process uses the difference from the last growing round tick.
        const elapsed: f32 = @floatFromInt(self.paused + 1);
        self.paused = 0;
        self.radius = @min(setup.limit, self.radius + setup.growth * elapsed);
    }
    while (setup.step < self.radius - self.generated) {
        if (self.ring >= setup.rings.len) return error.InvalidForest;
        for (setup.rings[self.ring]) |_| {
            _ = world.rng.next();
            _ = world.rng.next();
            _ = world.rng.next();
        }
        self.ring += 1;
        self.generated += setup.step;
    }
    const center = world.data.weapons[setup.slot].pos;
    for (setup.areas) |area| {
        const r = @min(if (zones_after_growth) self.generated else previous_radius, area.radius);
        for (0..world.bloons.items.len) |index| {
            const b = &world.bloons.items[index];
            if (b.hp == 0) continue;
            const distance = b.pos.sub(center).len2();
            const name = world.data.effects[area.effect].name;
            // Zoned.IsInZone (29aaf70) checks the transform and
            // DamageOverTimeZone.FilterBloon (10462c0). Neither
            // clips a grown vine to the visible rectangle.
            const inside = distance <= r * r;
            // Zoned.Process (29ab3a0) calls Exit only for a previous
            // member. A sibling born outside can inherit a mutator
            // without ever entering the zone.
            if (setup.areas.len > 1) {
                if (inside) {
                    try enterArea(world, b, area.effect, setup.slot);
                } else if (world.process_list.forest_members.remove(member(area.effect, b.id))) {
                    try leaveArea(world, index, area.effect);
                }
                continue;
            }
            if (members) |ids| {
                if (inside) try ids.put(b.id, {}) else if (!ids.remove(b.id)) continue;
            }
            if (!inside) {
                try leaveArea(world, index, area.effect);
            } else if (!status.has(b, world, name)) try status.attach(world, b, area.effect, setup.slot, 0);
        }
        if (setup.areas.len == 1) continue;
        for (world.process_list.forest_exits.items) |exit| {
            if (exit.effect != area.effect or exit.slot == model.none) continue;
            const index = world.factory.actor(exit.slot, world.bloons.items.len) orelse continue;
            try leaveArea(world, index, area.effect);
        }
    }
}

// VineRupture.Process (11a3550) advances one annulus per interval,
// including gaps. It resets growth when the last vine has exploded.
pub fn explode(self: *State, world: *World, setup: *const Setup) !void {
    const run = if (self.explosion) |*v| v else return;
    if (run.wait > 1) {
        run.wait -= 1;
        return;
    }
    for (setup.rings[run.current]) |pos| {
        const burst = Emission{ .weapon = setup.slot, .attack = run.spec.attack, .pos = pos };
        try burst.release(world);
    }
    try world.flush();
    run.current += 1;
    if (run.current == run.end) {
        self.* = .{ .radius = 0, .generated = 0, .ring = 0, .paused = self.paused };
    } else run.wait = run.spec.interval;
}

const Members = std.AutoHashMap(u32, void);

pub const Plant = struct {
    members: Members,
    zones_after_growth: bool = false,
    rings: []const []const Vec,
    state: State,

    pub fn clone(p: *Plant, a: std.mem.Allocator) !void {
        p.members = try p.members.cloneWithAllocator(a);
        const rings = try a.alloc([]const Vec, p.rings.len);
        for (rings, p.rings) |*dst, src| dst.* = try a.dupe(Vec, src);
        p.rings = rings;
    }

    pub fn ready(p: *const Plant) bool {
        if (p.state.explosion != null) return false;
        for (p.rings[0..p.state.ring]) |ring| if (ring.len != 0) return true;
        return false;
    }

    pub fn activate(p: *Plant, spec: Rupture) void {
        var first: usize = 0;
        var end = p.state.ring;
        while (first < end and p.rings[first].len == 0) first += 1;
        while (first < end and p.rings[end - 1].len == 0) end -= 1;
        if (first != end) p.state.explosion = .{ .current = first, .end = end, .spec = spec };
    }
};

pub const Config = specs.Config;

// Entity.AddBehaviorsOrUpdateModels (12735f0) skips equal models.
// SpiritOfTheForestModel.IsEqualAfterReferenceCheck (15adfa0) compares
// zone models, not the range of the owning tower or catalog indices.
pub fn changed(old: Config, new: Config, data: *const model.Inputs) bool {
    if (old.limit != new.limit or old.growth != new.growth or old.step != new.step or old.offset != new.offset or old.areas.len != new.areas.len) return true;
    for (old.areas, new.areas) |a, b| {
        if (a.radius != b.radius or a.on_screen != b.on_screen) return true;
        const prev = data.effects[a.effect];
        const next = data.effects[b.effect];
        if (prev.interval != next.interval or prev.delay != next.delay or prev.immediate != next.immediate) return true;
        if (prev.dot == next.dot) continue;
        if (prev.dot == model.none or next.dot == model.none) return true;
        const before = data.attacks[prev.dot];
        const after = data.attacks[next.dot];
        if (before.immune != after.immune or before.damage != after.damage) return true;
    }
    return false;
}

// SpiritOfTheForest.GeneratePositions (10c5270) visits alternate
// segments. Placement consumes two offset draws regardless of clipping.
// Retain path order within each annulus for VineRupture.ExplodeAtVine.
pub fn plant(c: Config, m: *Match, center: Vec, reach: f32) !Plant {
    const count: usize = @intFromFloat(c.limit / c.step);
    const a = m.storage.allocator();
    const buckets = try a.alloc(std.ArrayList(Vec), count + 1);
    @memset(buckets, .empty);
    for (m.data().setup.paths, m.catalog.caches) |path, cache| {
        var start: f32 = 0;
        while (start < path.length) : (start += 14) {
            const middle = (start + @min(start + 7, path.length)) * 0.5;
            if (path.effects.len != 0 and path.effect(middle).immune) continue;
            var p = if (cache.count != 0) cache.sample(middle) else path.point(cache, middle);
            p.x += m.rng.single() * c.offset - c.offset * 0.5;
            p.y += m.rng.single() * c.offset - c.offset * 0.5;
            if (@abs(p.x) > 150 or @abs(p.y) > 116) continue;
            const distance = p.sub(center).len2();
            for (buckets, 0..) |*bucket, i| {
                const lo = @as(f32, @floatFromInt(i)) * c.step;
                const hi = @as(f32, @floatFromInt(i + 1)) * c.step;
                if (lo * lo < distance and distance < hi * hi) {
                    try bucket.append(a, p);
                    break;
                }
            }
        }
    }
    const rings = try a.alloc([]const Vec, buckets.len);
    for (rings, buckets) |*ring, bucket| ring.* = bucket.items;
    return .{ .members = Members.init(a), .rings = rings, .state = .{ .radius = reach, .generated = 0, .ring = 0 } };
}
