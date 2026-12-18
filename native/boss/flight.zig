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

    fn height(a: Arc, t: f32) f32 {
        const knot: f32 = 1.0 / 3.0;
        const c = if (t < knot) a.rise else a.fall;
        const u = if (t < knot) t else t - knot;
        return ((c[0] * u + c[1]) * u + c[2]) * u + c[3];
    }
};
const arcs = [_]Arc{
    .{ .offset = .{ .x = 15, .y = 5 }, .rise = .{ -420.96878, 84.53584, 83.965683, 12.9 }, .fall = .{ -71.08606, -390.6619, 0, 34.69 } },
    .{ .offset = .{ .x = -16 }, .rise = .{ -102.05482, -200.97345, 168.00058, 12.9 }, .fall = .{ -134.13084, -366.857, 0, 42.79 } },
    .{ .offset = .{ .x = -0.2, .y = -24 }, .rise = .{ -512.35486, 80.569885, 117.07168, 1 }, .fall = .{ 1105.63855, -1164.5924, 0, 30 } },
};

pub fn launch(w: *World, source: *const Bloon, b: *Bloon, q: Batch) !void {
    // SpawnBloonsAction.SpawnBloon (1330ad0) cycles per action, even
    // across separate triggers of the same behavior.
    const key = (@as(u64, q.owner) << 32) | q.action;
    const entry = try w.boss.curves.getOrPut(w.alloc, key);
    const index: u8 = if (entry.found_existing) entry.value_ptr.* else 0;
    entry.value_ptr.* = @intCast((index + 1) % arcs.len);
    const arc = arcs[index];
    const to = b.pos;
    b.pos = source.pos.add(arc.offset.rotated(source.rotation + 180));
    b.altitude = geometry.height(source, w) + arc.height(0);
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

pub fn advance(w: *World) void {
    var keep: usize = 0;
    const flights = &w.boss.flights;
    for (flights.items) |v| {
        const b = &w.bloons.items[w.indexOf(v.id) orelse continue];
        const elapsed = w.clock - v.started;
        if (elapsed > v.frames) {
            b.invulnerable = false;
            b.landing = 0;
            b.affect(w.data.paths[b.path], w.data.layers[b.layer]);
            continue;
        }
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(v.frames));
        b.pos = v.from.add(v.to.sub(v.from).scaled(t));
        b.altitude = if (elapsed == v.frames) null else v.height + arcs[v.curve].height(t);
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
    w.clock = 100;
    advance(&w);
    try std.testing.expect(b.altitude == null and b.invulnerable);
    try std.testing.expectEqual(@as(f32, 90), b.pos.x);
    w.clock += 1;
    advance(&w);
    try std.testing.expect(!b.invulnerable and b.landing == 0);
    try std.testing.expectEqual(0, w.boss.flights.items.len);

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
