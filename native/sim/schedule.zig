//! Spawner.AddEmissions uses absolute single-precision time and stable group order.
const std = @import("std");
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const Allocator = std.mem.Allocator;
const Layer = model.Layer;

pub const Group = struct {
    layer: u32,
    count: u32,
    start: f32,
    end: f32,
    hp: u32 = 0,
    offset: f32 = 0,

    pub fn time(g: Group, index: u32) f32 {
        const span = g.end - g.start;
        if (g.count == 1) return g.offset + (g.start + span * 0.5);
        const step = span / @as(f32, @floatFromInt(g.count - 1));
        return g.offset + (g.start + step * @as(f32, @floatFromInt(index)));
    }
};

pub const Round = struct {
    groups: []const Group,
    reward: f64,
    income: f32,
};

pub const Splitter = struct {
    lanes: []const u32,
    period: u32 = 0,
    offset: u32 = 0,
    stop: bool = false,
    groups: []const u32 = &.{},
    moab: []const bool = &.{},
    prime: ?u32 = null,
    boss_override: ?u32 = null,
    boss_tags: []const u32 = &.{},
    connected: bool = false,
    switchable: bool = false,

    pub fn validate(s: Splitter, count: usize) !void {
        var n: usize = 0;
        for (s.groups) |group| {
            if (group == 0 or n + group > s.lanes.len) return error.InvalidRoundGroup;
            n += group;
        }
        if ((n != 0 and n != s.lanes.len) or (s.moab.len != 0 and s.moab.len != s.lanes.len)) return error.InvalidRoute;
        for (s.lanes) |id| if (id >= count) return error.InvalidRoute;
        if (s.prime) |id| if (id >= count) return error.InvalidRoute;
        if (s.boss_override) |id| if (id >= count) return error.InvalidRoute;
        for (s.boss_tags) |id| if (id >= count) return error.InvalidRoute;
    }

    // AlternateRoundMultiPathSplitter.SpawnRout (12a31e0) and
    // PossibleRoutsForRound (12a3150) share the zero-based round group.
    fn roundGroup(s: Splitter, round: u32) []const u32 {
        const group = (round - 1) % s.groups.len;
        var offset: usize = 0;
        for (s.groups[0..group]) |n| offset += n;
        return s.lanes[offset..][0..s.groups[group]];
    }

    // Spawner.GetAllPathsForRound (12b2be0) includes every enabled
    // route a splitter exposes, even on waves without that bloon class.
    // Alternate-round splitters narrow the set before following exits.
    pub fn markActive(s: Splitter, paths: []track.Path, round: u32) void {
        for (paths) |*p| p.active = false;
        if (s.period != 0) return track.markActive(paths, s.lane(round, 0));
        const roots = if (s.groups.len != 0) s.roundGroup(round) else s.lanes;
        for (roots) |id| track.markActive(paths, id);
        if (s.prime) |id| track.markActive(paths, id);
        for (s.boss_tags) |id| track.markActive(paths, id);
    }

    fn route(s: Splitter, paths: []const track.Path, round: u32, index: usize, is_moab: bool) u32 {
        if (s.prime) |lane_id| if (paths[lane_id].enabled and @import("../maps/map_events.zig").prime(round)) return lane_id;
        if (s.groups.len != 0) {
            const group = s.roundGroup(round);
            return group[index % group.len];
        }
        // MoabOnlySplitter.SpawnRout (12a6d70) uses the emission's original
        // index even when regular enemies and blimps interleave.
        if (s.moab.len != 0 or s.switchable) {
            var count: usize = 0;
            for (s.lanes, 0..) |id, i| {
                if (!paths[id].enabled or (s.moab.len != 0 and s.moab[i] != is_moab)) continue;
                count += 1;
            }
            const strict = count > 0;
            if (!strict) for (s.lanes) |id| {
                if (paths[id].enabled) count += 1;
            };
            if (count != 0) {
                var at = index % count;
                for (s.lanes, 0..) |id, i| {
                    if (!paths[id].enabled or (strict and s.moab.len != 0 and s.moab[i] != is_moab)) continue;
                    if (at == 0) return id;
                    at -= 1;
                }
            }
        }
        return s.lane(round, index);
    }

    // BossBloonManager.SpawnBoss (128b4b0) supplies emission index 0
    // and round -1. Spawner.Emit (12b2220) chooses an explicit override
    // even when the lane is disabled, otherwise it clamps the round to 0.
    pub fn bossLane(s: Splitter, paths: []const track.Path, is_moab: bool) u32 {
        if (s.boss_override) |id| return id;
        for (s.boss_tags) |id| if (paths[id].enabled) return id;
        return s.route(paths, 1, 0, is_moab);
    }

    pub fn lane(s: Splitter, round: u32, index: usize) u32 {
        const n = if (s.period == 0) index else (@as(usize, round) - 1 + s.offset) / s.period;
        return s.lanes[if (s.stop) @min(n, s.lanes.len - 1) else n % s.lanes.len];
    }
};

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
        std.mem.sort(model.Spawn, entries, {}, earlier);
        return .{ .entries = entries, .first = tick + 1, .duration = @intFromFloat(last) };
    }
};

pub const LayerInfo = struct {
    name: []const u8,
    base: []const u8,
    fixed: bool,
    ceramic: bool,
    fixed_leak: bool,
    leak_part: f32,
    bonus: f32,
    test_bloon: bool,
};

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
