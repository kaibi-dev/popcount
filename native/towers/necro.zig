//! Shared graveyard collection and undead emission. Reanimation spends the
//! oldest credits first. All random choices share the round's buffered stream.
const std = @import("std");
const model = @import("../catalog/model.zig");
const Vec = @import("../core/track.zig").Vec;
const World = @import("../sim/world.zig").World;
const Cycle = @import("weapon.zig").Cycle;
const supply = @import("supply.zig");

const Lane = struct {
    path: u32,
    middle: f32,
    limit: f32 = 0,
};

pub const Grave = struct {
    owner: i64,
    pos: Vec,
    reach: f32,
    prince: bool,
    capacity: u32,
    decay: u32,
    rate_cap: u32,
    rate_unit: u32,
    damage_cap: u32,
    damage_unit: u32,
    buckets: [4]u32,
    paths: []const Lane,
    selected: ?Lane = null,
    lane: u32,

    pub fn aim(g: *Grave, world: *World, pos: Vec) !void {
        g.selected = try g.destination(world, pos);
    }

    pub fn destination(g: *const Grave, world: *const World, pos: Vec) !Lane {
        for (world.data.weapons[0..world.data.firing]) |w| {
            if (w.owner != g.owner) continue;
            const a = world.attack(w.attack);
            const wave = a.undead orelse continue;
            if (wave.prince) continue;
            var options = supply.Segments{ .paths = world.data.paths, .caches = world.caches, .origin = w.pos, .reach = a.reach };
            var result: ?Lane = null;
            var best: f32 = 100;
            while (options.visible(world, if (a.through) null else w.height + a.eject[2])) |q| {
                const dist = pos.sub(q.pos).len2();
                if (dist > best or dist == best and result != null) continue;
                best = dist;
                result = .{ .path = q.path, .middle = q.center };
            }
            return result orelse error.InvalidGraveTarget;
        }
        return error.MissingLauncher;
    }

    pub fn valid(g: Grave, paths: usize) bool {
        if (g.decay >= g.buckets.len or g.rate_cap > 5 or g.damage_cap > 10 or
            g.capacity > 1_000_000 or g.rate_unit == 0 or g.damage_unit == 0) return false;
        for (g.buckets) |n| if (n > g.capacity) return false;
        for (g.paths) |p| if (p.path >= paths) return false;
        if (g.selected) |p| if (p.path >= paths) return false;
        return g.paths.len == 0 or g.lane < g.paths.len;
    }

    pub fn total(g: *const Grave) u32 {
        return @reduce(.Add, @as(@Vector(4, u32), g.buckets));
    }

    pub fn attack(g: *const Grave, levels: []const u32, base: u32) u32 {
        if (levels.len == 0) return base;
        return levels[@min(levels.len - 1, g.total() / g.damage_unit)];
    }

    fn assign(g: *Grave, world: *World, count: u32) u32 {
        var amount = count;
        if (world.data.late_round) {
            amount = 0;
            for (0..count) |_| amount += world.rng.between(7, 11);
        }
        const excess = (g.total() + amount) -| g.capacity;
        g.buckets[g.decay] += amount - excess;
        return excess;
    }

    pub fn deduct(g: *Grave, cost: u32) void {
        var left = cost;
        for (&g.buckets) |*stored| {
            const spend = @min(stored.*, left);
            stored.* -= spend;
            left -= spend;
            if (left == 0) break;
        }
    }

    fn target(g: *Grave, world: *const World) ?Lane {
        if (g.selected) |p| return p;
        for (0..g.paths.len) |i| {
            const lane = (g.lane + 1 + i) % g.paths.len;
            const p = g.paths[lane];
            for (world.bloons.items) |b| {
                if (b.hp != 0 and b.path == p.path and b.distance < p.limit) {
                    g.lane = @intCast(lane);
                    return p;
                }
            }
        }
        return null;
    }

    fn eligible(g: *const Grave, pos: Vec) bool {
        return g.total() < g.capacity and g.pos.sub(pos).len2() <= g.reach * g.reach;
    }
};

// NecromancerZone.OnBloonDegrade runs once for the entire DamageResult.
// A capped Prince allows another eligible wizard to receive the event.
pub fn credit(world: *World, pos: Vec, count: u32) void {
    var candidates: u32 = 0;
    for (world.data.graves) |*g| {
        if (!g.eligible(pos)) continue;
        if (g.prince) {
            if (g.assign(world, count) == 0) return;
        } else candidates += 1;
    }
    if (candidates == 0) return;
    var choice = world.rng.between(0, candidates - 1);
    for (world.data.graves) |*g| {
        if (g.prince or !g.eligible(pos)) continue;
        if (choice == 0) {
            _ = g.assign(world, count);
            break;
        }
        choice -= 1;
    }
}

pub const Wave = struct {
    prince: bool,
    scatter: u32,
    radius: f32,
    minimum: u32,
    maximum: u32 = 1,
    limit: u32 = 1,
    extra: u32 = 1,
    capacity: u32 = 0,
    decay: u32 = 0,
    rate_unit: u32 = 1,
    rate_cap: u32 = 0,
    damage_unit: u32 = 1,
    damage_cap: u32 = 0,

    pub fn valid(q: Wave) bool {
        return q.decay < 4 and q.rate_unit > 0 and q.rate_cap <= 5 and q.damage_cap <= 10 and
            q.damage_unit > 0 and q.capacity <= 1000000 and q.minimum > 0 and (q.prince or q.maximum >= q.minimum) and q.maximum <= 128 and
            q.extra > 0 and q.limit > 0 and q.limit <= 1_000_000 and q.scatter < 1_000_000;
    }

    pub fn emit(q: Wave, world: *World, w: model.Weapon, slot: u32, cycle: *Cycle) !void {
        const g = &world.data.graves[w.grave];
        const total = g.total();
        if (total < q.minimum) return;
        const target = g.target(world) orelse return;
        const a = world.attack(w.attack);
        var payload = w.attack;
        var count: u32 = 1;
        var remaining: u32 = 0;
        var period = a.period;
        if (q.prince) {
            if (@as(f32, @floatFromInt(total)) >= @as(f32, @floatFromInt(g.capacity)) * 0.7) payload = a.alternate;
        } else {
            const capacity = @min(total, q.limit);
            count = @min(capacity, q.maximum);
            if (count > q.minimum) count = world.rng.between(q.minimum, count);
            remaining = capacity - count;
            const rate = [_]f32{ 1, 0.9, 0.8, 0.7, 0.6, 0.5 };
            const level = @min(g.rate_cap, total / g.rate_unit);
            period = @intFromFloat(@max(1, model.roundEven(a.rate * rate[level] * 60)));
        }
        const attack = world.attack(payload);
        cycle.ready = world.tick +| period;
        cycle.last_emission = world.clock;
        try world.fires.append(world.alloc, .{ .owner = w.owner, .attack = w.attack, .rate = period, .offset = 0, .last = cycle.last_emission });
        const path = world.data.paths[target.path];
        const cache = world.caches[target.path];
        for (0..count) |_| {
            var cost: u32 = 1;
            if (remaining > 0) {
                const extra = world.rng.between(1, @min(remaining, q.extra));
                cost += extra;
                remaining -= extra;
            }
            var distance = target.middle;
            if (g.selected == null or q.prince) {
                const back = world.rng.between(0, q.scatter) + q.scatter / 2;
                distance = @max(0, distance - @as(f32, @floatFromInt(back)));
            }
            // NecromancerEmission.Emit (f38ba0) stores the offset on
            // TravelAlongPath before adding it to the path coordinates.
            var offset = Vec.randomOffset(&world.rng, q.radius);
            if (cache.count != 0) offset.y -= 4;
            const pos = path.pathPoint(cache, distance).add(offset);
            const pierce = if (q.prince) attack.pierce else attack.pierce + @as(f32, @floatFromInt(cost));
            try world.addShot(.{
                .id = world.next_shot,
                .weapon = slot,
                .attack = payload,
                .pos = pos,
                .origin = pos,
                .dir = .{ .y = 1 },
                .ttl = attack.lifetime,
                .height = cache.height(distance) + 20,
                .pierce = pierce,
                .step = attack.step,
                .radius = attack.radius,
                .motion = .{ .rail = .{ .path = target.path, .distance = distance, .offset = offset, .dz = 20, .reverse = true } },
            });
            world.next_shot += 1;
            g.deduct(if (q.prince) @intFromFloat(pierce) else cost);
        }
        if (w.variants != null) world.data.allies[w.recipient].state.use();
    }
};

// Each grave uses the furthest visible seven-unit segment of each lane.
// Buckets follow the owner across upgrades and changes to local ranges.
pub fn bind(world: *World, count: usize, old: ?*const World) !void {
    if (count == 0) return;
    const graves = try world.alloc.alloc(Grave, count);
    var initialized: usize = 0;
    var spots: supply.Spots = .empty;
    for (world.data.weapons[0..world.data.firing]) |w| {
        if (w.grave == model.none) continue;
        const a = world.attack(w.attack);
        const q = a.undead orelse continue;
        if (q.prince) continue;
        if (w.grave != initialized) return error.InvalidGrave;
        const g = &graves[initialized];
        initialized += 1;
        try supply.segments(world, &spots, w.pos, a.reach, if (a.through) null else w.height + a.eject[2]);
        var lanes: std.ArrayList(Lane) = .empty;
        for (spots.items) |spot| {
            const lane = Lane{ .path = spot.path, .middle = spot.center, .limit = @min(world.data.paths[spot.path].length, spot.center + 3.5) };
            if (lanes.items.len != 0 and lanes.items[lanes.items.len - 1].path == lane.path) {
                lanes.items[lanes.items.len - 1] = lane;
            } else try lanes.append(world.alloc, lane);
        }
        g.* = .{ .owner = w.owner, .pos = w.pos, .reach = a.reach, .prince = false, .capacity = q.capacity, .decay = q.decay, .rate_cap = q.rate_cap, .rate_unit = q.rate_unit, .damage_cap = q.damage_cap, .damage_unit = q.damage_unit, .buckets = @splat(0), .paths = lanes.items, .lane = 0 };
        if (old) |source| {
            for (source.data.graves) |prev| {
                if (prev.owner != w.owner) continue;
                g.buckets = prev.buckets;
                g.lane = @intCast(prev.lane % @max(1, lanes.items.len));
                if (prev.selected) |prior| for (g.paths) |p| {
                    if (prior.path == p.path) g.selected = prior;
                };
                break;
            }
        }
    }
    if (initialized != count) return error.MissingLauncher;
    for (world.data.weapons[0..world.data.firing]) |w| {
        if (w.grave == model.none) continue;
        if (world.attack(w.attack).undead) |q| if (q.prince) {
            graves[w.grave].prince = true;
        };
    }
    world.data.graves = graves;
}
