//! Fixed-resolution spatial rasters and exact legal placement masks for ML policies.
//! Covers the canonical BTD6 playfield [-150, 150] x [-116, 116] at 4x4 resolution (75x58).
const std = @import("std");
const sim = @import("../sim/match.zig");
const Match = sim.Match;
const track = @import("../core/track.zig");
const Vec = track.Vec;
const graph = @import("../catalog/catalog.zig");

pub const width: usize = 75;
pub const height: usize = 58;
pub const cells: usize = width * height;
pub const cell_size: f32 = 4.0;
pub const min_x: f32 = -150.0;
pub const min_y: f32 = -116.0;

pub const static_channels: usize = 10;
pub const dynamic_channels: usize = 8;
pub const static_len: usize = static_channels * cells;
pub const dynamic_len: usize = dynamic_channels * cells;

pub const StaticChannel = enum(usize) {
    land = 0,
    water = 1,
    shallow = 2,
    track = 3,
    unplaceable = 4,
    los_blocker = 5,
    height_norm = 6,
    track_progress = 7,
    track_cov_32 = 8,
    track_cov_50 = 9,
};

pub const DynamicChannel = enum(usize) {
    tower_footprint = 0,
    tower_range = 1,
    camo_cov = 2,
    bloon_rbe_log = 3,
    moab_hp_log = 4,
    camo_bloon = 5,
    lead_bloon = 6,
    threat_progress = 7,
};

pub inline fn cellCenter(gx: usize, gy: usize) Vec {
    return .{
        .x = min_x + (@as(f32, @floatFromInt(gx)) + 0.5) * cell_size,
        .y = min_y + (@as(f32, @floatFromInt(gy)) + 0.5) * cell_size,
    };
}

pub inline fn worldToCell(p: Vec) ?struct { gx: usize, gy: usize } {
    if (!std.math.isFinite(p.x) or !std.math.isFinite(p.y)) return null;
    const fx = (p.x - min_x) / cell_size;
    const fy = (p.y - min_y) / cell_size;
    if (fx < 0 or fy < 0) return null;
    const gx: usize = @intFromFloat(fx);
    const gy: usize = @intFromFloat(fy);
    if (gx >= width or gy >= height) return null;
    return .{ .gx = gx, .gy = gy };
}

fn channelSlice(buf: []f32, ch: usize) []f32 {
    return buf[ch * cells ..][0..cells];
}

const PathSample = struct {
    x: f32,
    y: f32,
    progress: f32,
};

/// Fills a [10, 58, 75] CHW float32 terrain and route-coverage raster.
pub fn fillStatic(m: *const Match, out: []f32) !void {
    if (out.len != static_len) return error.InvalidBufferLength;
    @memset(out, 0);

    const d = m.data();
    const terrain = d.setup.terrain;
    const areas = terrain.areas;
    const surfaces = d.surfaces;

    var samples: std.ArrayList(PathSample) = .empty;
    defer samples.deinit(std.heap.page_allocator);
    for (d.setup.paths, m.catalog.caches) |*path, cache| {
        if (!path.visible()) continue;
        var dist = @max(0.0, path.spawn);
        const end = @max(dist, path.leak);
        while (dist <= end) : (dist += 3.5) {
            const pt = path.point(cache, dist);
            const prog = std.math.clamp(path.progress(dist), 0.0, 1.0);
            try samples.append(std.heap.page_allocator, .{ .x = pt.x, .y = pt.y, .progress = prog });
            if (samples.items.len >= 4096) break;
        }
        if (samples.items.len >= 4096) break;
    }

    const ch_land = channelSlice(out, @backingInt(StaticChannel.land));
    const ch_water = channelSlice(out, @backingInt(StaticChannel.water));
    const ch_shallow = channelSlice(out, @backingInt(StaticChannel.shallow));
    const ch_track = channelSlice(out, @backingInt(StaticChannel.track));
    const ch_unplace = channelSlice(out, @backingInt(StaticChannel.unplaceable));
    const ch_los = channelSlice(out, @backingInt(StaticChannel.los_blocker));
    const ch_height = channelSlice(out, @backingInt(StaticChannel.height_norm));
    const ch_prog = channelSlice(out, @backingInt(StaticChannel.track_progress));
    const ch_cov32 = channelSlice(out, @backingInt(StaticChannel.track_cov_32));
    const ch_cov50 = channelSlice(out, @backingInt(StaticChannel.track_cov_50));

    const r_track2: f32 = 8.0 * 8.0;
    const r32_2: f32 = 32.0 * 32.0;
    const r50_2: f32 = 50.0 * 50.0;

    var max_cov32: f32 = 1.0;
    var max_cov50: f32 = 1.0;

    for (0..height) |gy| {
        for (0..width) |gx| {
            const idx = gy * width + gx;
            const p = cellCenter(gx, gy);

            var matched = false;
            for (areas, surfaces) |area, surf| {
                if (!area.inside(p)) continue;
                matched = true;
                if (surf.land) ch_land[idx] = 1.0;
                if (surf.water) ch_water[idx] = 1.0;
                if (surf.shallow) ch_shallow[idx] = 1.0;
                if (area.track) ch_track[idx] = 1.0;
                if (area.height >= 250.0 or (!surf.land and !surf.water and !surf.shallow)) {
                    ch_unplace[idx] = 1.0;
                }
                if (area.height >= 25.0) ch_los[idx] = 1.0;
                ch_height[idx] = std.math.clamp(area.height / 100.0, 0.0, 1.0);
                break;
            }
            if (!matched) {
                ch_unplace[idx] = 1.0;
            }

            if (ch_los[idx] == 0.0) {
                if (terrain.stops(p, 0.0, 2.0)) ch_los[idx] = 1.0;
            }

            var cov32: f32 = 0.0;
            var cov50: f32 = 0.0;
            var best_prog: f32 = 0.0;
            var on_track = false;
            for (samples.items) |s| {
                const dx = p.x - s.x;
                const dy = p.y - s.y;
                const d2 = dx * dx + dy * dy;
                if (d2 <= r50_2) {
                    cov50 += 1.0;
                    if (d2 <= r32_2) {
                        cov32 += 1.0;
                        if (d2 <= r_track2) {
                            on_track = true;
                            if (s.progress > best_prog) best_prog = s.progress;
                        }
                    }
                }
            }
            if (on_track) {
                ch_track[idx] = 1.0;
                ch_prog[idx] = best_prog;
            }
            ch_cov32[idx] = cov32;
            ch_cov50[idx] = cov50;
            if (cov32 > max_cov32) max_cov32 = cov32;
            if (cov50 > max_cov50) max_cov50 = cov50;
        }
    }

    const inv32 = 1.0 / max_cov32;
    const inv50 = 1.0 / max_cov50;
    for (0..cells) |i| {
        ch_cov32[i] *= inv32;
        ch_cov50[i] *= inv50;
    }
}

/// Fills a [8, 58, 75] CHW float32 dynamic combat raster (towers, ranges, bloons).
pub fn fillDynamic(m: *const Match, out: []f32) !void {
    if (out.len != dynamic_len) return error.InvalidBufferLength;
    @memset(out, 0);

    const d = m.data();
    const ch_foot = channelSlice(out, @backingInt(DynamicChannel.tower_footprint));
    const ch_range = channelSlice(out, @backingInt(DynamicChannel.tower_range));
    const ch_camo_cov = channelSlice(out, @backingInt(DynamicChannel.camo_cov));
    const ch_rbe = channelSlice(out, @backingInt(DynamicChannel.bloon_rbe_log));
    const ch_moab = channelSlice(out, @backingInt(DynamicChannel.moab_hp_log));
    const ch_camo_b = channelSlice(out, @backingInt(DynamicChannel.camo_bloon));
    const ch_lead_b = channelSlice(out, @backingInt(DynamicChannel.lead_bloon));
    const ch_threat = channelSlice(out, @backingInt(DynamicChannel.threat_progress));

    // Scatter placed towers into footprint, range coverage, and camo coverage channels.
    for (m.towers.items) |*t| {
        const shape = d.shop[t.shop].shape.scaled(t.terrain.scale);
        const foot_r = @max(shape.radius, @max(shape.width, shape.height) * 0.5);
        const foot_r2 = foot_r * foot_r;
        const range = m.effectiveRange(t);
        const range2 = range * range;
        const has_camo = m.canTargetCamo(t);
        const scan_r = @max(foot_r, @min(range, 160.0));

        const min_gx: usize = if (t.pos.x - scan_r <= min_x) 0 else @min(width - 1, @as(usize, @intFromFloat(@max(0.0, (t.pos.x - scan_r - min_x) / cell_size))));
        const max_gx: usize = @min(width - 1, @as(usize, @intFromFloat(@max(0.0, (t.pos.x + scan_r - min_x) / cell_size))));
        const min_gy: usize = if (t.pos.y - scan_r <= min_y) 0 else @min(height - 1, @as(usize, @intFromFloat(@max(0.0, (t.pos.y - scan_r - min_y) / cell_size))));
        const max_gy: usize = @min(height - 1, @as(usize, @intFromFloat(@max(0.0, (t.pos.y + scan_r - min_y) / cell_size))));

        if (min_gx > max_gx or min_gy > max_gy) continue;
        var gy = min_gy;
        while (gy <= max_gy) : (gy += 1) {
            var gx = min_gx;
            while (gx <= max_gx) : (gx += 1) {
                const c = cellCenter(gx, gy);
                const dx = c.x - t.pos.x;
                const dy = c.y - t.pos.y;
                const d2 = dx * dx + dy * dy;
                const idx = gy * width + gx;
                if (d2 <= foot_r2) ch_foot[idx] = 1.0;
                if (d2 <= range2) {
                    ch_range[idx] += 0.25;
                    if (has_camo) ch_camo_cov[idx] += 0.5;
                }
            }
        }
    }

    for (0..cells) |i| {
        if (ch_range[i] > 1.0) ch_range[i] = 1.0;
        if (ch_camo_cov[i] > 1.0) ch_camo_cov[i] = 1.0;
    }

    // Scatter live bloons into density and threat channels.
    if (m.world) |*w| {
        for (w.bloons.items) |*b| {
            const cell = worldToCell(b.pos) orelse continue;
            const idx = cell.gy * width + cell.gx;
            const layer = w.data.layers[b.layer];
            const hp: f32 = @floatFromInt(b.health());
            const rbe = hp + layer.leak;
            ch_rbe[idx] += rbe;
            if (layer.moab) ch_moab[idx] += hp;
            if (layer.camo and !b.revealed) ch_camo_b[idx] += layer.leak;
            if (layer.lead) ch_lead_b[idx] += layer.leak;
            const prog = std.math.clamp(w.data.paths[b.path].progress(b.distance), 0.0, 1.0);
            if (prog > ch_threat[idx]) ch_threat[idx] = prog;
        }
        // Log-compress raw density sums for stable neural inputs.
        for (0..cells) |i| {
            if (ch_rbe[i] > 0) ch_rbe[i] = @log(1.0 + ch_rbe[i]);
            if (ch_moab[i] > 0) ch_moab[i] = @log(1.0 + ch_moab[i]);
            if (ch_camo_b[i] > 0) ch_camo_b[i] = @log(1.0 + ch_camo_b[i]);
            if (ch_lead_b[i] > 0) ch_lead_b[i] = @log(1.0 + ch_lead_b[i]);
        }
    }
}

/// Fills a 75x58 exact legal placement bitmask for `shop` using Match.location:
///   bit 0 (0x01): geometrically placeable
///   bit 1 (0x02): geometrically placeable AND currently affordable & in stock
/// Optional `prices` (when non-null) receives Match.price at each placeable cell.
pub fn fillSiteMask(m: *const Match, shop: u32, mask: []u8, prices: ?[]f32) !void {
    if (mask.len != cells) return error.InvalidBufferLength;
    if (prices) |p| if (p.len != cells) return error.InvalidBufferLength;
    @memset(mask, 0);
    if (prices) |p| @memset(p, 0);

    const d = m.data();
    if (shop >= d.shop.len) return error.UnavailableTower;
    const item = d.shop[shop];
    const in_stock = item.available and m.stock[shop].remaining != 0 and m.towers.items.len < graph.max_towers;
    const site_prices = m.has_discounts or d.maps.buffed;
    const base_price = m.price(shop, .{});

    for (0..height) |gy| {
        for (0..width) |gx| {
            const idx = gy * width + gx;
            const pos = cellCenter(gx, gy);
            if (m.location(shop, pos, -1) == null) continue;
            const cost = if (site_prices) m.price(shop, pos) else base_price;
            var bits: u8 = 0x01;
            if (in_stock and cost <= m.cash) bits |= 0x02;
            mask[idx] = bits;
            if (prices) |p| p[idx] = cost;
        }
    }
}

test "cell center and worldToCell round-trip across the 75x58 grid" {
    for (0..height) |gy| {
        for (0..width) |gx| {
            const p = cellCenter(gx, gy);
            const mapped = worldToCell(p).?;
            try std.testing.expectEqual(gx, mapped.gx);
            try std.testing.expectEqual(gy, mapped.gy);
        }
    }
    try std.testing.expect(worldToCell(.{ .x = -150.1, .y = 0 }) == null);
    try std.testing.expect(worldToCell(.{ .x = 150.1, .y = 0 }) == null);
    try std.testing.expect(worldToCell(.{ .x = 0, .y = -116.1 }) == null);
    try std.testing.expect(worldToCell(.{ .x = 0, .y = 116.1 }) == null);
}
