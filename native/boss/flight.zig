//! MoveWithAnimator.Attatched (13597c0) stores the destination separately
//! from distanceTravelled. Process (1359cc0) interpolates XY and evaluates
//! the vertical curve relative to the already offset launch position.
const Vec = @import("../core/track.zig").Vec;
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const Batch = @import("state.zig").Batch;
const geometry = @import("../bloons/geometry.zig");

// Build 27219645, GameData.animCurves. Right, left and rear share a
// knot at one third. Store the two cubic polynomials in local time.
const Arc = struct {
    offset: Vec,
    rise: [4]f32,
    fall: [4]f32,
    blimp: [4]f32,

    fn height(a: Arc, t: f32, moab: bool) f32 {
        const knot: f32 = 1.0 / 3.0;
        const c = if (t < knot) a.rise else if (moab) a.blimp else a.fall;
        const u = if (t < knot) t else t - knot;
        return ((c[0] * u + c[1]) * u + c[2]) * u + c[3];
    }
};
const arcs = [_]Arc{
    .{ .offset = .{ .x = 15, .y = 5 }, .rise = .{ -420.96878, 84.53584, 83.965683, 12.9 }, .fall = .{ -71.08606, -390.6619, 0, 34.69 }, .blimp = .{ -746.08624, 284.33826, 0, 34.69 } },
    .{ .offset = .{ .x = -16 }, .rise = .{ -102.05482, -200.97345, 168.00058, 12.9 }, .fall = .{ -134.13084, -366.857, 0, 42.79 }, .blimp = .{ -809.13104, 308.14316, 0, 42.79 } },
    .{ .offset = .{ .x = -0.2, .y = -24 }, .rise = .{ -512.35486, 80.569885, 117.07168, 1 }, .fall = .{ 1105.63855, -1164.5924, 0, 30 }, .blimp = .{ 430.63828, -489.59222, 0, 30 } },
};

pub fn launch(w: *World, source: *const Bloon, b: *Bloon, q: Batch) !void {
    // SpawnBloonsAction.SpawnBloon (1330ad0) cycles per action, even
    // across separate triggers of the same behavior.
    if (q.max == 0) {
        try w.boss.flights.append(w.alloc, .{
            .id = b.id,
            .from = source.pos,
            .to = b.pos,
            .height = geometry.height(source, w),
            .curve = 0,
            .rotation = source.rotation + 180,
            .started = w.clock,
            .frames = q.animation,
        });
        b.pos = source.pos;
        b.altitude = geometry.height(source, w);
        b.landing = @import("../catalog/model.zig").none;
        return;
    }
    const key = (@as(u64, q.owner) << 32) | q.action;
    const entry = try w.boss.curves.getOrPut(w.alloc, key);
    const index: u8 = if (entry.found_existing) entry.value_ptr.* else 0;
    entry.value_ptr.* = @intCast((index + 1) % arcs.len);
    const arc = arcs[index];
    const to = b.pos;
    b.pos = source.pos.add(arc.offset.rotated(source.rotation + 180));
    b.altitude = geometry.height(source, w) + arc.height(0, w.data.layers[b.layer].moab);
    try w.boss.flights.append(w.alloc, .{
        .id = b.id,
        .from = b.pos,
        .to = to,
        .height = b.altitude.?,
        .curve = index,
        .started = w.clock,
        .frames = q.animation,
    });
}

fn curve(t: f32, start: f32, end: f32, y0: f32, y1: f32, m0: f32, m1: f32) f32 {
    const dt = end - start;
    const dy = y1 - y0;
    const d0 = m0 * dt;
    const d1 = m1 * dt;
    const inv = 1 / dt;
    const a = (d0 + d1 - 2 * dy) * inv * inv * inv;
    const b = (3 * dy - 2 * d0 - d1) * (inv * inv);
    const u = t - start;
    return ((a * u + b) * u + m0) * u + y0;
}

pub fn advance(w: *World) void {
    var keep: usize = 0;
    const flights = &w.boss.flights;
    for (flights.items) |v| {
        const b = &w.bloons.items[w.indexOf(v.id) orelse continue];
        const elapsed = w.clock - v.started;
        if (v.rotation) |rotation| {
            if (w.clock >= b.landing) {
                b.invulnerable = false;
                continue;
            }
            const layer = w.data.layers[b.layer];
            if (elapsed <= v.frames) {
                const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(v.frames));
                const apex: f32 = if (layer.moab) 57 else 50;
                const slope: f32 = if (layer.moab) 42.16216 else 16.216217;
                const d = if (t < 0.4) curve(t, 0, 0.4, 0, apex, 0, slope) else curve(t, 0.4, 1.2333333, apex, if (layer.moab) 70 else 55, slope, 0);
                b.pos = v.from.add((Vec{ .y = -d }).rotated(rotation));
                b.altitude = if (elapsed == v.frames) null else v.height + if (t < 0.4) @as(f32, 0) else curve(t, 0.4, 1.2333333, 0, if (layer.moab) -60 else -160, 0, 0);
            }
            if (elapsed >= v.frames) {
                const delta = v.to.sub(b.pos);
                const length = @sqrt(delta.len2());
                if (length <= 3 * layer.step) {
                    b.landing = w.clock +| 1;
                } else b.pos = b.pos.add(delta.scaled(1 / length).scaled(layer.step));
            }
            flights.items[keep] = v;
            keep += 1;
            continue;
        }
        if (elapsed == v.frames) @import("../bloons/status.zig").replaceRoundClone(b, w);
        if (elapsed > v.frames) {
            b.invulnerable = false;
            b.landing = 0;
            b.affect(w.data.paths[b.path], w.data.layers[b.layer]);
            continue;
        }
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(v.frames));
        b.pos = v.from.add(v.to.sub(v.from).scaled(t));
        const height = arcs[v.curve].height(t, w.data.layers[b.layer].moab);
        b.altitude = if (elapsed == v.frames) null else v.height + height;
        flights.items[keep] = v;
        keep += 1;
    }
    flights.items.len = keep;
}

test "thrown bloons reach track height before their first targetable tick" {
    const std = @import("std");
    const none = @import("../catalog/model.zig").none;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try World.initPrepared(arena.allocator(), .{
        .tick = 0,
        .clock = 10,
        .lives = 100,
        .shield = 0,
        .cash = 0,
        .next_bloon = 2,
        .next_shot = 1,
        .firing = 0,
        .paths = &.{.{ .length = 100, .spawn = 0, .leak = 100, .segments = &.{.{ 0, 0, 1, 0, 100 }} }},
        .layers = &.{.{ .hp = 1, .step = 1, .speed = 60, .radius = 1, .danger = 1, .cash = 1, .leak = 1, .properties = 0, .camo = false, .moab = false, .distribute = true }},
        .bloons = &.{.{ .id = 1, .layer = 0, .hp = 1, .path = 0, .distance = 90, .pos = .{}, .wave = none, .landing = 101, .invulnerable = true }},
        .boss_stages = &.{.{ .number = 40, .deadline = 41, .layer = 0 }},
        .schedule = &.{},
        .attacks = &.{},
        .weapons = &.{},
        .shots = &.{},
    }, &.{.{ .count = 0, .height_count = 0, .heights = null, .points = &.{} }});
    const b = &w.bloons.items[0];
    try w.boss.flights.append(w.alloc, .{
        .id = b.id,
        .from = .{},
        .to = .{ .x = 90 },
        .height = 192.9,
        .curve = 0,
        .started = 10,
        .frames = 90,
    });
    w.clock = 40;
    advance(&w);
    try std.testing.expectApproxEqAbs(@as(f32, 227.59), b.altitude.?, 0.0001);
    try std.testing.expectEqual(@as(f32, 30), b.pos.x);
    try std.testing.expectEqual(@as(f32, 90), b.distance);
    try std.testing.expectApproxEqAbs(@as(f32, 227.62407), 192.9 + arcs[0].height(@as(f32, 31) / 90, true), 0.0001);
    try w.boss.cloned_speed.put(w.alloc, b.id, .{ .layer = b.layer, .speed = 50, .previous_hp = 1 });
    b.speed = 50;
    w.clock = 100;
    advance(&w);
    try std.testing.expect(b.altitude == null and b.invulnerable);
    try std.testing.expect(!w.boss.cloned_speed.contains(b.id) and b.speed == null);
    try std.testing.expectEqual(@as(f32, 90), b.pos.x);
    w.clock += 1;
    advance(&w);
    try std.testing.expect(!b.invulnerable and b.landing == 0);
    try std.testing.expectEqual(0, w.boss.flights.items.len);

    // Spew launches from the boss, then approaches its own track point.
    var source = b.*;
    source.pos = .{};
    source.rotation = -180;
    source.altitude = 180;
    b.pos = .{ .y = -55 };
    b.invulnerable = true;
    try launch(&w, &source, b, .{ .owner = 0, .wave = none, .path = 0, .layer = 0, .started = w.clock, .animation = 90 });
    w.clock += 36;
    advance(&w);
    try std.testing.expectEqual(@as(f32, -50), b.pos.y);
    try std.testing.expectEqual(@as(f32, 180), b.altitude.?);
    w.clock += 54;
    advance(&w);
    try std.testing.expect(b.altitude == null and b.invulnerable);
    w.clock += 1;
    advance(&w);
    try std.testing.expect(!b.invulnerable and w.boss.flights.items.len == 0);

    // Generated followers survive an ordinary wave boundary.
    const calendar = @import("calendar.zig");
    try std.testing.expect(calendar.cleared(&w));
    b.wave = 0;
    try std.testing.expect(!calendar.cleared(&w));
    w.boss.event.current = 0;
    w.boss.event.deadline = 41;
    try std.testing.expect(!calendar.expired(&w, 40));
    try std.testing.expect(calendar.expired(&w, 41));
    try std.testing.expect(w.boss.failed and w.lives == 0);
}
