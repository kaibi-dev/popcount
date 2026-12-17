const track = @import("../../core/track.zig");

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
    pub fn roundGroup(s: Splitter, round: u32) []const u32 {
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

    pub fn route(s: Splitter, paths: []const track.Path, round: u32, index: usize, is_moab: bool) u32 {
        if (s.prime) |lane_id| if (paths[lane_id].enabled and @import("map_events.zig").prime(round)) return lane_id;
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
