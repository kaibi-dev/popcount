//! Popcount's offline simulation kernel. All pointer ranges are owned and validated
//! by the scenario compiler. No heap, clocks, OS calls or callbacks in a rollout.
const std = @import("std");

const Sample = extern struct { x: f64, y: f64, left: f64 };
const Spawn = extern struct {
    path: [*]const Sample,
    length: u32,
    frame: u32,
    hp: i32,
};
const Wave = extern struct { spawns: [*]const Spawn, count: u32 };
const Enemy = extern struct { path: [*]const Sample, start: u32, last: u32, hp: i32 };
const Tower = extern struct {
    x: f64,
    y: f64,
    radius: f64,
    ready: u64,
    dealt: u64,
    damage: i32,
    period: i32,
    target: u32,
    next: [3]u32, // per-path upgrade index, zero ends the chain
};
const Upgrade = extern struct { cost: i32, damage: i32, period: i32, next: u32, radius: f64 };
const Site = extern struct { tower: Tower, price: i32 };
const Result = extern struct { tick: u64, cash: i64, lives: u32, round: u32 };
const Scenario = extern struct {
    waves: [*]const Wave,
    sites: [*]const Site,
    upgrades: [*]const Upgrade,
    rounds: u32,
    site_count: u32,
    income: i32,
    cash: i32,
    lives: u32,
};

fn squared(x: f64, y: f64) f64 {
    return x * x + y * y;
}

fn fire(t: *Tower, enemies: []Enemy, state: *Result, frame: u32) bool {
    if (t.ready > state.tick) return false;
    const radius2 = t.radius * t.radius;
    var best: ?*Enemy = null;
    var score = std.math.inf(f64);
    for (enemies) |*e| {
        if (e.hp == 0) continue;
        const p = e.path[frame - e.start];
        const d2 = squared(p.x - t.x, p.y - t.y);
        if (d2 > radius2) continue;
        const rank = switch (t.target) {
            0 => p.left,
            1 => -@as(f64, @floatFromInt(e.hp)),
            else => d2,
        };
        if (rank < score) {
            best = e;
            score = rank;
        }
    }
    if (best) |e| {
        const hit = @min(t.damage, e.hp);
        t.dealt += @intCast(hit);
        t.ready = state.tick + @as(u64, @intCast(t.period));
        e.hp -= hit;
        if (e.hp == 0) {
            state.cash += 1;
            return true;
        }
    }
    return false;
}

// An enemy's age indexes its immutable trajectory. Only deaths and exits
// require moving data. Keep arrival order for simultaneous targeting ties.
fn play(wave: Wave, towers: []Tower, work: [*]Enemy, state: *Result) void {
    var active: usize = 0;
    var next: usize = 0;
    var frame: u32 = 0;
    var first_exit: u32 = std.math.maxInt(u32);
    const origin = state.tick;
    while (true) {
        if (active == 0 and next < wave.count) {
            frame = wave.spawns[next].frame;
        }
        while (next < wave.count and wave.spawns[next].frame == frame) : (next += 1) {
            const s = wave.spawns[next];
            const last = frame + s.length - 1;
            work[active] = .{ .path = s.path, .start = frame, .last = last, .hp = s.hp };
            first_exit = @min(first_exit, last);
            active += 1;
        }
        state.tick = origin + frame;
        var compact = first_exit == frame;
        var ready: u64 = std.math.maxInt(u64);
        for (towers) |*t| {
            if (fire(t, work[0..active], state, frame)) compact = true;
            ready = @min(ready, t.ready);
        }
        if (compact) {
            var kept: usize = 0;
            first_exit = std.math.maxInt(u32);
            for (work[0..active]) |e| {
                if (e.hp == 0) continue;
                if (e.last == frame) {
                    state.lives -|= 1;
                } else {
                    work[kept] = e;
                    first_exit = @min(first_exit, e.last);
                    kept += 1;
                }
            }
            active = kept;
        }
        if (state.lives == 0 or (active == 0 and next == wave.count)) break;
        // During cooldowns an arrival or exit may still happen before a shot.
        const arrival = if (next < wave.count) wave.spawns[next].frame else std.math.maxInt(u32);
        frame = @intCast(@min(arrival, first_exit, @max(frame + 1, ready -| origin)));
    }
    state.tick += 1;
}

export fn popcount_wave(wave: *const Wave, towers: [*]Tower, count: u32, work: [*]Enemy, state: *Result) void {
    play(wave.*, towers[0..count], work, state);
}

fn buyUpgrade(s: *const Scenario, towers: []Tower, state: *Result) bool {
    for (towers) |*t| {
        for (&t.next) |*index| {
            if (index.* == 0) continue;
            const up = s.upgrades[index.*];
            if (up.cost > state.cash) continue;
            state.cash -= up.cost;
            t.radius += up.radius;
            t.damage += up.damage;
            t.period += up.period;
            index.* = up.next;
            return true;
        }
    }
    return false;
}

fn bestPlacement(s: *const Scenario, towers: []const Tower, cash: i64) ?Site {
    // Sites already have static terrain checks and stable coverage ranking.
    sites: for (s.sites[0..s.site_count]) |site| {
        if (site.price > cash) continue;
        for (towers) |t| {
            if (squared(site.tower.x - t.x, site.tower.y - t.y) < 100) continue :sites;
        }
        return site;
    }
    return null;
}

// Opening -1 forces waiting. Subsequent decisions use the greedy policy.
// Return the one-based index of a failed branch, zero on success.
export fn popcount_batch(s: *const Scenario, openings: [*]const i32, count: u32, work: [*]Enemy, out: [*]Result) u32 {
    var towers: [256]Tower = undefined;
    for (openings[0..count], 0..) |opening, i| {
        var state = Result{ .tick = 0, .cash = s.cash, .lives = s.lives, .round = 1 };
        var n: usize = 0;
        for (0..256) |decision| {
            if (decision > 0 and buyUpgrade(s, towers[0..n], &state)) continue;
            const site: ?Site = if (decision == 0) blk: {
                if (opening == -1) break :blk null;
                if (opening < 0 or opening >= s.site_count) return @intCast(i + 1);
                break :blk s.sites[@intCast(opening)];
            } else bestPlacement(s, towers[0..n], state.cash);
            if (site) |pick| {
                if (pick.price > state.cash) return @intCast(i + 1);
                towers[n] = pick.tower;
                n += 1;
                state.cash -= pick.price;
                continue;
            }
            play(s.waves[state.round - 1], towers[0..n], work, &state);
            if (state.lives == 0) break;
            state.cash += s.income;
            if (state.round == s.rounds) break;
            state.round += 1;
        } else return @intCast(i + 1);
        out[i] = state;
    }
    return 0;
}

export fn popcount_abi() u32 {
    return 2;
}

test "idle skips, simultaneous arrivals, cooldown and last-frame leak" {
    const path = [_]Sample{.{ .x = 0, .y = 1, .left = 1 }};
    const spawn = Spawn{ .path = &path, .length = 1, .frame = 40, .hp = 2 };
    const wave = [_]Spawn{ spawn, spawn };
    var work: [2]Enemy = undefined;
    var towers = [_]Tower{.{ .x = 0, .y = 0, .radius = 1, .ready = 0, .dealt = 0, .damage = 3, .period = 4, .target = 0, .next = .{ 0, 0, 0 } }};
    var state = Result{ .tick = 10, .cash = 0, .lives = 1, .round = 1 };
    play(.{ .spawns = &wave, .count = 2 }, &towers, &work, &state);
    try std.testing.expect(state.tick == 51 and state.cash == 1 and state.lives == 0);
    try std.testing.expect(towers[0].dealt == 2 and towers[0].ready == 54);
}
