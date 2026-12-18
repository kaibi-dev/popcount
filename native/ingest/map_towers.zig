//! Resolve scene-only PowerModel records after the ordinary tower graph.
const std = @import("std");
const Node = @import("json.zig").Node;
const Builder = @import("attacks.zig").Builder;
const actor = @import("../catalog/types/map_features.zig").Actor;
const powers = @import("../catalog/types/map_features.zig").Towers;
const track = @import("../core/track.zig");
const Vec = track.Vec;

fn remap(index: []const u32, raw: u32) !u32 {
    if (raw >= index.len) return error.UnknownMapArea;
    return index[raw];
}

// CalculatePossibleOffsets (1249950) uses the same chord spacing on
// every ring. Generate the offsets once, independent of tower placement.
fn offsets(a: std.mem.Allocator, r: Node) ![]const Vec {
    if (try r.flag("force")) return &.{};
    const low = try r.read(f32, "minimum");
    const high = try r.read(f32, "maximum");
    const step = try r.read(f32, "step");
    if (low <= 0 or low >= high or high > 1000 or step <= 0 or (high - low) / step > 1000) return error.InvalidReleaseRadius;
    var points: std.ArrayList(Vec) = .empty;
    const count: u32 = @intFromFloat((high - low) / step);
    for (0..count) |ring| {
        const radius = @as(f32, @floatFromInt(ring)) * step + low;
        try points.append(a, .{ .y = radius });
        const ratio = (step * 0.5) / radius;
        const angle = if (ratio <= 1) 2 * (std.math.asin(ratio) * track.degrees) else 90;
        var i: u32 = 1;
        while (@as(f32, @floatFromInt(i)) * angle < (360 - angle) + 0.01) : (i += 1) {
            if (points.items.len >= 4096) return error.TooManyOffsets;
            try points.append(a, Vec.forward(@as(f32, @floatFromInt(i)) * angle).scaled(radius));
        }
    }
    return points.items;
}

fn prepare(b: *Builder, p: Node, tr: ?actor.Tracking) !u32 {
    const id = try b.register(p, .payload);
    if (id >= b.attacks.items.len) return error.MissingMapProjectile;
    if (tr) |q| {
        b.attacks.items[id].collision.exclude |= q.exclude;
        b.attacks.items[id].filter.exclude |= q.exclude;
    }
    return id;
}

fn device(b: *Builder, r: Node) !?actor.Spec {
    if (!r.exists()) return null;
    const tr = r.get("tracking");
    const tracking = if (tr.exists()) try tr.record(b.a, actor.Tracking, .{
        .exclude = try b.layers.tag(try tr.str("bloonTagFilter")),
    }) else null;
    const raw = try r.items("upgrades");
    const upgrades = try b.a.alloc(actor.Upgrade, raw.len);
    for (raw, upgrades) |u, *q| {
        const cost = try u.read(f32, "cost");
        if (cost <= 0 or cost > 1e9) return error.InvalidMapUpgrade;
        q.* = .{ .cost = @intFromFloat(cost), .payload = try prepare(b, try u.need("payload"), tracking) };
    }
    return try r.record(b.a, actor.Spec, .{
        .hook = if (r.has("hook")) try @import("abilities.zig").grapple(b, r.get("hook")) else null,
        .tracking = tracking,
        .payload = try prepare(b, try r.need("payload"), tracking),
        .upgrades = upgrades,
    });
}

pub fn load(b: *Builder, r: Node, index: []const u32) !?powers.Spec {
    if (!r.exists()) return null;
    const name = try r.str("name");
    const profile = try b.shop.rows.need(name);
    var q = try r.record(b.a, powers.Spec, .{
        .shop = b.shop.family(name),
        .blocked = try profile.flag("blockSelling"),
        .offsets = try offsets(b.a, r),
        .device = try device(b, profile.get("mapActor")),
    });
    if (q.crypt) |*c| {
        for (&c.cells) |*i| i.* = try remap(index, i.*);
        for (&c.graves) |*i| i.* = try remap(index, i.*);
    }
    return q;
}
