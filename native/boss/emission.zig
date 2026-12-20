//! Scheduled boss emissions use the normal bloon allocator, paths and shared
//! RNG. A batch retains its fractional interval until the final frame calculation.
const std = @import("std");
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const state = @import("state.zig");
const spec = @import("spec.zig");
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const Batch = state.Batch;

pub fn queue(w: *World, q: Batch) !void {
    if (w.boss.batches.items.len >= model.max_entities) return error.TooManyBossEmissions;
    try w.boss.batches.append(w.alloc, q);
}

// SpawnBloonsAction.PerformAction (1330880) stores elapsed + 1 plus
// floor(i * spawnOverTime * 60) for each child of the action.
pub fn trigger(w: *World, parent: *const Bloon, event: spec.Event, times: u32) !void {
    if (times == 0) return;
    const s = w.boss.actor(parent);
    const config = s.spec(w);
    for (config.spawns, 0..) |q, action| {
        if (q.event != event) continue;
        const layer = q.layers[@min(s.grave.tier, q.layers.len - 1)];
        for (0..times) |_| try queue(w, .{
            .owner = parent.encounter,
            .path = parent.path,
            .wave = parent.wave,
            .layer = layer,
            .started = w.clock +| 1,
            .count = q.count,
            .interval = q.interval,
            .ahead = q.ahead,
            .min = q.min,
            .max = q.max,
            .animation = q.animation,
            .protected = q.protected,
            .action = @intCast(action),
        });
    }
}

// SpawnInitialPack (1377950) spaces the opening pack across 300 frames.
// Spawner.AddEmissions retains the tower-set immunity from enqueue time.
pub fn rocks(w: *World, b: *const Bloon, q: spec.Shell, count: u32) !void {
    if (count == 0) return;
    try queue(w, .{
        .owner = b.encounter,
        .path = b.path,
        .wave = b.wave,
        .layer = q.rocks,
        .origin = .entrance,
        .started = w.clock +| 1,
        .count = count,
        .spacing = @max(1, 300 / @as(f32, @floatFromInt(count))),
        .immunity = if (q.inherit) w.boss.actor(b).immunity else 0,
    });
}

pub fn position(w: *World, b: *Bloon, distance: f32) void {
    const layer = w.data.layers[b.layer];
    b.distance = distance;
    if (distance < 0 or distance >= w.data.paths[b.path].length) {
        if (!track.Cursor.route(w.junctions, w.data.paths, &b.path, &b.distance, layer.moab)) {
            b.distance = std.math.clamp(b.distance, 0, w.data.paths[b.path].length);
        }
    }
    const path = w.data.paths[b.path];
    b.pos = path.point(w.caches[b.path], b.distance);
    if (layer.circles.len != 0) {
        b.orient(path.heading(b.distance));
        w.collisionAxis(b.layer).* = b.axis;
    }
    b.affect(path, layer);
}

// SpawnBloonsAction.SpawnBloon (1330ad0) samples from combined path
// lengths and retries when the chosen point lies beyond the leak limit.
fn target(w: *World, b: *const Bloon, q: Batch) f32 {
    if (q.max <= 0) return b.distance + q.ahead;
    const path = w.data.paths[b.path];
    const leak = path.leak + path.after;
    // Path.get_MaxDistUntilSpawn (12b0270) subtracts the current path.
    const total = leak + ((path.before + (path.length - path.spawn)) - path.length);
    const band = (q.max - q.min) * total;
    const lower = q.min * total;
    const limit = leak * q.max;
    // A short branch can have no feasible sample within the interval.
    if (lower + q.min >= limit) return limit;
    for (0..1024) |_| {
        const d: f32 = @floatCast(w.rng.double() * @as(f64, band) + @as(f64, lower));
        if (d + q.min <= limit) return @min(d, limit);
    }
    return limit;
}

fn child(w: *World, q: Batch) anyerror!bool {
    if (w.bloons.items.len >= model.max_entities) return error.TooManyBloons;
    const owner = &w.boss.actors.items[q.owner];
    const source = owner.bloon(w);
    if (q.origin != .entrance and source == null) return false;
    const index = w.bloons.items.len;
    const layer = w.data.layers[q.layer];
    var b = @import("../bloons/bloon.zig").spawn(w, .{
        .frame = w.frame,
        .path = if (q.origin == .entrance) q.path else source.?.path,
        .layer = q.layer,
        .hp = q.hp orelse layer.hp,
    });
    b.wave = q.wave;
    if (owner.spec(w).behavior == .MiniLych or owner.spec(w).behavior == .Tombstone)
        try @import("lych.zig").undead(w, &b, owner);
    if (q.origin != .entrance) position(w, &b, target(w, source.?, q));
    if (q.animation != 0 and q.protected) {
        b.invulnerable = true;
        b.landing = w.clock +| q.animation +| 1;
        try @import("flight.zig").launch(w, source.?, &b, q);
    }
    try w.addBloon(b);
    // SpawnBloonsAction (1330ad0) and SpawnTombstoneBloonsAction
    // (1331f90) create the entity directly. Only Spawner.Emit (12b2220)
    // dispatches BloonManager.BloonSpawned (13099d0) to spawn listeners.
    w.record(.spawn, null, index, index, null, null);
    if (layer.encounter != model.none) try @import("runtime.zig").enter(w, &w.bloons.items[index]);
    const live = &w.bloons.items[index];
    if (live.encounter != model.none) {
        const s = w.boss.actor(live);
        s.parent = q.owner;
        if (q.immunity != 0) s.immunity = q.immunity;
        if (q.origin == .segment) @import("serpent.zig").attach(w, s);
    }
    return true;
}

pub fn advance(w: *World, parent: ?u32) !void {
    const jobs = &w.boss.batches;
    const initial = jobs.items.len;
    var keep: usize = 0;
    for (0..initial) |i| {
        // onSpawn may add both a new actor and more batches.
        var q = jobs.items[i];
        // Skip cancelled callbacks when their owner was destroyed before
        // its next process turn. Entrance packs live on the spawner.
        const actor = &w.boss.actors.items[q.owner];
        const detached = actor.bloon(w) == null;
        if (detached and q.origin != .entrance) continue;
        const ready = if (parent) |slot| q.owner == slot else q.origin == .segment or detached;
        if (!ready) {
            jobs.items[keep] = q;
            keep += 1;
            continue;
        }
        while (q.index < q.count and q.due() <= w.clock) : (q.index += 1) {
            if (!try child(w, q)) {
                q.index = q.count;
                break;
            }
        }
        if (q.index < q.count) {
            jobs.items[keep] = q;
            keep += 1;
        }
    }
    if (initial != keep) {
        const added = jobs.items.len - initial;
        std.mem.copyForwards(Batch, jobs.items[keep..][0..added], jobs.items[initial..]);
        jobs.items.len = keep + added;
    }
}
