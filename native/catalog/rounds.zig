//! FreeplayRoundManager.GetRoundEmissions (12a4c30). Round generation uses
//! its own Park–Miller stream. Neither previewing a round nor forking a match
//! may advance the buffered stream used by towers and projectiles.
const std = @import("std");
const schedule = @import("types/schedule.zig");
const model = @import("model.zig");
const Seeded = @import("../core/random.zig").Seeded;
const Group = schedule.Group;
const Round = schedule.Round;
const LayerInfo = schedule.LayerInfo;
const Layer = model.Layer;
const Allocator = std.mem.Allocator;
const Program = @import("types/freeplay.zig").Program;

fn allowance(n: u32, draw: f32) f32 {
    var value: f32 = undefined;
    if (n > 100) {
        value = @floatFromInt(n * 4000 - 225000);
    } else {
        const r: f32 = @floatFromInt(n);
        value = std.math.pow(f32, r, 7.7) * 5.0e-11 + std.math.pow(f32, r, 1.75) + 20;
        if (n <= 50) value = value / 160 * (400 - r * 3) * (r * 0.01 + 1) * 0.6;
    }
    if (n > 1) value -= (draw - 0.5) * value;
    return value;
}

pub fn fill(p: *const Program, a: Allocator, start: u32, rounds: []Round, seed: i32) !void {
    if (p.first == 0) return;
    const indices = try a.alloc(u16, p.entries.len);
    defer a.free(indices);
    for (rounds, 0..) |*r, i| {
        const n = start + @as(u32, @intCast(i));
        if (n < p.first) continue;
        r.groups = try select(p, a, n, seed, indices);
    }
}

fn select(p: *const Program, a: Allocator, n: u32, seed: i32, order: []u16) ![]const Group {
    var random = Seeded.init(seed +% @as(i32, @intCast(n)));
    for (order, 0..) |*id, i| id.* = @intCast(i);
    // ShuffleInPlace<T> (1c2cb10) uses Range(i, Count) for every index,
    // even the final singleton. Filtering before shuffling changes the draw.
    for (order, 0..) |*id, i| {
        const j = random.range(@intCast(i), @intCast(order.len));
        std.mem.swap(u16, id, &order[j]);
    }
    var budget = allowance(n, random.single());
    var result: std.ArrayList(Group) = .empty;
    var offset: f32 = 0;
    var total: usize = 0;
    for (order) |id| {
        const entry = &p.entries[id];
        if (entry.score > budget or !entry.eligible(n)) continue;
        var g = entry.group;
        total += g.count;
        if (total > model.max_entities) return error.InvalidSchedule;
        g.offset = offset;
        offset = g.time(g.count - 1);
        if (offset > 1000000) return error.InvalidSchedule;
        try result.append(a, g);
        budget -= entry.score;
    }
    return result.items;
}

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
