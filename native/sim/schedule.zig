//! Spawner.AddEmissions uses absolute single-precision time and stable group order.
const std = @import("std");
const specs = @import("../catalog/types/schedule.zig");
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const Allocator = std.mem.Allocator;
const Layer = model.Layer;
pub const Group = specs.Group;
pub const Round = specs.Round;
pub const Splitter = specs.Splitter;

pub const Schedule = struct {
    entries: []const model.Spawn = &.{},
    duration: u32 = 0,
    first: u32 = 0,

    fn earlier(_: void, a: model.Spawn, b: model.Spawn) bool {
        return a.frame < b.frame;
    }

    // At large ticks more than one integer maps to the same float.
    fn firstDue(tick: u32, t: f32) !u32 {
        const due = @as(f32, @floatFromInt(tick)) + t;
        const hi = @min(0x7fffffff, tick + model.max_frames);
        if (tick >= hi or due > @as(f32, @floatFromInt(hi))) return error.ClockLimit;
        if (due < 16777216) return @max(1, @as(u32, @intFromFloat(@max(0, @ceil(due)))) -| tick);
        var lo = tick + 1;
        var last: u32 = hi;
        while (lo < last) {
            const mid = lo + (last - lo) / 2;
            if (@as(f32, @floatFromInt(mid)) < due) lo = mid + 1 else last = mid;
        }
        return lo - tick;
    }

    pub fn build(alloc: Allocator, splitter: Splitter, paths: []const track.Path, layers: []const Layer, number: u32, groups: []const Group, tick: u32) !Schedule {
        var count: usize = 0;
        for (groups) |g| {
            count += g.count;
            if (count > model.max_entities or g.layer >= layers.len or g.start > g.end or
                g.start < -1000000 or g.end > 1000000 or g.end < 0) return error.InvalidSchedule;
        }
        const entries = try alloc.alloc(model.Spawn, count);
        var index: usize = 0;
        var emission: usize = 0;
        var last: f32 = 0;
        for (groups) |g| {
            for (0..g.count) |j| {
                const t = g.time(@intCast(j));
                const layer = &layers[g.layer];
                entries[index] = .{
                    .frame = try firstDue(tick, t),
                    .path = if (layer.is_boss) splitter.bossLane(paths, layer.moab) else splitter.route(paths, number, emission, layer.moab),
                    .layer = g.layer,
                    .hp = if (g.hp > 0) g.hp else layers[g.layer].hp,
                };
                index += 1;
                if (!layer.is_boss) emission += 1;
                last = @max(last, t);
            }
        }
        @import("../core/stable_sort.zig").sort(model.Spawn, entries, {}, earlier);
        return .{ .entries = entries, .first = tick + 1, .duration = @intFromFloat(last) };
    }
};

pub const LayerInfo = specs.LayerInfo;

fn health(round: u32) f32 {
    const starts = [_]u32{ 81, 101, 125, 151, 251, 301, 401, 501 };
    const steps = [_]f32{ 0.02, 0.05, 0.15, 0.35, 1, 1.5, 2.5, 5 };
    var increase: f32 = 0;
    for (starts, steps, 0..) |start, step, i| {
        if (round < start) break;
        const last = if (i + 1 < starts.len) @min(round, starts[i + 1] - 1) else round;
        increase += @as(f32, @floatFromInt(last - start + 1)) * step;
    }
    return 1 + @min(99999, increase);
}

pub fn scale(alloc: Allocator, base: []const Layer, info: []const LayerInfo, children_first: []const u32, super_tag: u64, number: u32) ![]const Layer {
    if (number <= 80) return base;
    const layers = try alloc.dupe(Layer, base);
    const multiplier = health(number);
    var speed = @as(f32, @floatFromInt(number - 80)) * 0.02;
    for ([_]u32{ 101, 151, 201, 252 }, [_]f32{ 0.18, 0.4, 0.5, 0.48 }) |n, add| {
        if (number >= n) speed += add;
    }
    var stun: f32 = 1;
    for ([_]u32{ 150, 200, 250, 300, 350 }, [_]f32{ 0.1, 0.2, 0.3, 0.4, 0.5 }) |n, loss| {
        if (number >= n) stun = 1 - loss;
    }
    for (children_first) |i| {
        const q = info[i];
        const b = &layers[i];
        if (!q.fixed) {
            if (!b.moab) {
                if (b.children.len > 1) b.children = b.children[0..1];
                if (q.ceramic) {
                    b.hp *|= 6;
                    b.cash += q.bonus;
                    b.tags |= super_tag;
                }
            } else if (!q.test_bloon) {
                b.hp = @intFromFloat(@min(4294967040, model.roundEven(@as(f32, @floatFromInt(b.hp)) * multiplier)));
            }
            b.speed *= 1 + speed;
            b.step = b.speed * (1.0 / 60.0);
            b.stun_scale = stun;
        }
        b.below = 0;
        b.total_layers = 1;
        var cash: f64 = b.cash;
        // ChangeCeramicsAndChildren (12e4c90) compensates the ceramic for
        // the removed branch using the old child total. BloonsChangedForModel
        // (12e4b70) then clears the cached totals. GetTotalLeakDamage
        // (14b75f0) recursively sums the new children, even inside blimps.
        const update_leak = !q.fixed and !q.fixed_leak and b.children.len != 0;
        if (update_leak) {
            b.leak = if (q.ceramic) base[i].leak - base[b.children[0]].leak else q.leak_part;
        }
        for (b.children) |child| {
            const x = layers[child];
            if (update_leak) b.leak += x.leak;
            b.below +|= x.below +| x.hp;
            b.total_layers +|= x.total_layers;
            cash += x.total_cash;
        }
        b.total_cash = @floatCast(cash);
    }
    return layers;
}
