//! Shared graveyard collection and undead emission. Reanimation spends the
//! oldest credits first. All random choices share the round's buffered stream.
const std = @import("std");
const specs = @import("../catalog/types/necro.zig");
const model = @import("../catalog/model.zig");
const Vec = @import("../core/track.zig").Vec;
const World = @import("../sim/world.zig").World;
const Cycle = @import("weapon.zig").Cycle;
const supply = @import("supply.zig");

const Lane = specs.Lane;
pub const Grave = specs.Grave;

pub fn aim(g: *Grave, world: *World, pos: Vec) !void {
    g.selected = try destination(g, world, pos);
}

pub fn destination(g: *const Grave, world: *const World, pos: Vec) !Lane {
    for (world.data.weapons[0..world.data.firing]) |w| {
        if (w.owner != g.owner) continue;
        const a = world.attack(w.attack);
        const wave = a.get(.undead) orelse continue;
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

fn targetLane(g: *Grave, world: *const World) ?Lane {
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

// NecromancerZone.OnBloonDegrade runs once for the entire DamageResult.
// A capped Prince allows another eligible wizard to receive the event.
pub fn credit(world: *World, pos: Vec, count: u32) void {
    var candidates: u32 = 0;
    for (world.data.graves) |*g| {
        if (!g.eligible(pos)) continue;
        if (g.prince) {
            if (assign(g, world, count) == 0) return;
        } else candidates += 1;
    }
    if (candidates == 0) return;
    var choice = world.rng.between(0, candidates - 1);
    for (world.data.graves) |*g| {
        if (g.prince or !g.eligible(pos)) continue;
        if (choice == 0) {
            _ = assign(g, world, count);
            break;
        }
        choice -= 1;
    }
}

pub const Wave = specs.Wave;

pub fn emit(q: Wave, world: *World, w: model.Weapon, slot: u32, cycle: *Cycle) !void {
    const g = &world.data.graves[w.grave];
    const total = g.total();
    if (total < q.minimum) return;
    const target = targetLane(g, world) orelse return;
    const a = world.attack(w.attack);
    var payload = w.attack;
    var count: u32 = 1;
    var remaining: u32 = 0;
    var period = a.period;
    if (q.prince) {
        if (@as(f32, @floatFromInt(total)) >= @as(f32, @floatFromInt(g.capacity)) * 0.7) payload = a.value(.alternate);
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
        const q = a.get(.undead) orelse continue;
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
        if (world.attack(w.attack).get(.undead)) |q| if (q.prince) {
            graves[w.grave].prince = true;
        };
    }
    world.data.graves = graves;
}
