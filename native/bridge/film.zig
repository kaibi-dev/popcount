//! Sample observations from a private match. Thinning only discards pictures
//! between decisions. It never advances the clock past a command or a boundary.
const std = @import("std");
const View = @import("../actions/decisions.zig").View;
const observe = @import("../replay/observe.zig");
const match = @import("../sim/match.zig");
const max_frames = @import("../catalog/model.zig").max_frames;
const heap = std.heap.smp_allocator;

// The browser uses the same affordable placement mask as the simulator.
// Site prices can differ across the map because nearby towers grant discounts.
const Shop = struct {
    const Offer = struct {
        name: []const u8,
        price: f32,
        sites: std.ArrayList([3]f32) = .empty,
    };
    offers: []Offer,

    fn read(film: *Film) !Shop {
        const m = film.m;
        const view = try View.read(m);
        const offers = try film.a.alloc(Offer, view.shop_count);
        for (offers, m.data().shop, 0..) |*offer, item, i| {
            offer.* = .{ .name = item.name, .price = view.shop[i].price };
        }
        for (view.actions[0..view.count], view.choices[0..view.count]) |action, choice| {
            if (action.op != @backingInt(match.Op.place)) continue;
            if (film.site_count == 4_000_000) return error.TooManyPlacementSamples;
            const offer = &offers[action.shop];
            if (offer.sites.items.len == 0 or choice.cost < offer.price) offer.price = choice.cost;
            try offer.sites.append(film.a, .{ choice.x, choice.y, choice.cost });
            film.site_count += 1;
        }
        return .{ .offers = offers };
    }

    pub fn jsonStringify(shop: Shop, writer: *std.json.Stringify) !void {
        try writer.beginObject();
        for (shop.offers) |offer| {
            try writer.objectField(offer.name);
            try writer.write(.{ .available = offer.sites.items.len != 0, .price = offer.price, .sites = offer.sites.items });
        }
        try writer.endObject();
    }
};

const Sample = struct {
    tick: u32,
    wave: u32,
    lives: f64,
    shield: f64,
    cash: f64,
    active: bool,
    units: [][7]f64,
    projectiles: [][4]f64,
    shots: [0]u32 = .{},
    shop: ?Shop = null,

    fn deinit(s: Sample) void {
        heap.free(s.units);
        heap.free(s.projectiles);
    }

    fn coordinate(value: f32) f64 {
        return @round(@as(f64, value) * 1000) / 1000;
    }

    fn read(film: *Film) !Sample {
        const m = film.m;
        const f = try observe.Frame.read(m, true);
        const units = try heap.alloc([7]f64, f.bloon_count);
        errdefer heap.free(units);
        // Frame.read preserves actor order. Read round-scaled health and
        // heading here without changing the observer ABI or trace summaries.
        for (units, f.bloons[0..f.bloon_count], 0..) |*unit, enemy, i| {
            const world = &m.world.?;
            const actor = &world.bloons.items[i];
            const layer = &world.data.layers[enemy.layer];
            const heading = if (layer.circles.len != 0) actor.rotation else if (layer.moab or layer.is_boss) world.data.paths[enemy.path].heading(enemy.distance) else 90;
            unit.* = .{
                coordinate(enemy.pos.x),               coordinate(enemy.pos.y),    @floatFromInt(enemy.hp),
                @floatFromInt(film.lanes[enemy.path]), @floatFromInt(enemy.layer), @floatFromInt(layer.hp),
                coordinate(90 - heading),
            };
        }
        const projectiles = try heap.alloc([4]f64, f.shot_count);
        errdefer heap.free(projectiles);
        for (projectiles, f.shots[0..f.shot_count], 0..) |*point, shot, i| {
            // Stationary economy pickups follow the moving projectiles.
            const shots = m.world.?.shots.items;
            const angle = if (i < shots.len) 90 - shots[i].dir.rotation() else 0;
            point.* = .{ coordinate(shot.pos.x), coordinate(shot.pos.y), @floatFromInt(shot.owner), coordinate(angle) };
        }
        return .{
            .tick = f.tick,
            .wave = f.round,
            .lives = f.lives,
            .shield = f.shield,
            .cash = f.cash,
            .active = m.active,
            .units = units,
            .projectiles = projectiles,
            .shop = if (m.active) null else try Shop.read(film),
        };
    }
};

pub const Film = struct {
    a: std.mem.Allocator,
    m: *match.Match,
    lanes: []const usize,
    frames: std.ArrayList(Sample) = .empty,
    map_states: std.ArrayList(std.json.Value) = .empty,
    ends: std.ArrayList(usize) = .empty,
    stride: u32 = 1,
    samples: usize = 0,
    site_count: usize = 0,

    pub fn deinit(f: *Film) void {
        for (f.frames.items) |s| s.deinit();
        f.frames.deinit(heap);
        f.ends.deinit(heap);
    }

    pub fn begin(f: *Film) !void {
        try f.record();
        try f.ends.append(heap, 0);
    }

    fn compact(f: *Film) !void {
        if (f.stride >= 1 << 20) return error.TooManyBoundarySamples;
        f.stride *= 2;
        var count: usize = 0;
        var end: usize = 0;
        for (f.frames.items, 0..) |s, i| {
            if (end < f.ends.items.len and f.ends.items[end] == i) {
                f.ends.items[end] = count;
                end += 1;
            } else if (s.tick % f.stride != 0) {
                f.samples -= s.units.len + s.projectiles.len;
                s.deinit();
                continue;
            }
            f.frames.items[count] = s;
            count += 1;
        }
        f.frames.shrinkRetainingCapacity(count);
    }

    fn record(f: *Film) !void {
        const s = try Sample.read(f);
        errdefer s.deinit();
        const n = s.units.len + s.projectiles.len;
        while (f.frames.items.len >= 30_000 or f.samples + n > 250_000) try f.compact();
        try f.frames.append(heap, s);
        f.samples += n;
    }

    /// A timed trace supplies the next command tick. An idle action instead
    /// runs until the current wave finishes (within the engine limit).
    pub fn step(f: *Film, action: match.Action, stop: ?u32) !void {
        const m = f.m;
        try m.apply(action);
        const limit = stop orelse m.tick +| max_frames;
        if (limit < m.tick or limit - m.tick > max_frames) return error.InvalidTiming;
        if (m.active and m.tick < limit) {
            while (m.active and m.tick < limit) {
                try m.advance(@min(limit - m.tick, f.stride - m.tick % f.stride), true);
                if (m.active and m.tick < limit) try f.record();
            }
            if (stop == null and m.active) return error.RoundLimit;
        }
        if (stop) |until| {
            if (m.tick < until) try m.advance(until - m.tick, false);
            if (m.tick != until) return error.InvalidTiming;
        }
        try f.record();
        try f.ends.append(heap, f.frames.items.len - 1);
    }
};
