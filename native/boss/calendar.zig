//! BossGameData.DefaultSpawnRounds is a static initializer (dabc40).
//! Metadata field reference 36 resolves to field 73454, an int[5] at
//! global-metadata.dat + 11446208 in build 27219645. Round numbers are
//! zero-based there and one-based everywhere in the public interface.
const std = @import("std");
const model = @import("../catalog/model.zig");
const spec = @import("spec.zig");
const out = @import("../assets/output.zig");
const Table = @import("../ingest/layers.zig").Table;
const Match = @import("../sim/match.zig").Match;
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const Text = []const u8;
const rounds = [_]u32{ 39, 59, 79, 99, 119 };
pub const last = rounds[rounds.len - 1] + 20;

pub const Stage = struct {
    number: u32,
    deadline: u32,
    layer: u32,
};

pub fn resolve(name: Text) !spec.Family {
    const family = std.meta.stringToEnum(spec.Family, name) orelse return error.UnknownBoss;
    return if (family.main()) family else error.UnknownBoss;
}

pub const Plan = struct {
    models: []const Text = &.{},
    metadata: out.Node = .{},
};

pub fn plan(a: std.mem.Allocator, family: ?spec.Family, elite: bool, first: u32, end: u32) !Plan {
    const boss = family orelse {
        if (elite) return error.MissingBoss;
        return .{};
    };
    if (!boss.main()) return error.UnknownBoss;
    var stages = out.array(a);
    var models: std.ArrayList(Text) = .empty;
    for (rounds, 0..) |round, i| {
        const number = round + 1;
        if (number < first or number > end) continue;
        const name = try std.fmt.allocPrint(a, "{s}{s}{d}", .{ @tagName(boss), if (elite) "Elite" else "", i + 1 });
        const deadline = if (i + 1 == rounds.len) last else rounds[i + 1];
        try models.append(a, name);
        try out.add(a, &stages, .{ .number = number, .deadline = @min(end, deadline), .bloon = name });
    }
    if (models.items.len == 0) return error.NoBossInRoundRange;
    return .{
        .models = models.items,
        .metadata = try out.node(a, .{ .family = @tagName(boss), .elite = elite, .stages = stages }),
    };
}

pub fn compile(t: *const Table, row: out.Node) ![]const Stage {
    if (!row.exists()) return &.{};
    const family = try resolve(try row.str("family"));
    const elite = try row.read(bool, "elite");
    const rows = try row.items("stages");
    if (rows.len == 0 or rows.len > rounds.len) return error.InvalidBossCalendar;
    const stages = try t.a.alloc(Stage, rows.len);
    for (rows, stages) |source, *stage| {
        const layer = try t.index(try source.str("bloon"));
        const index = t.layers[layer].encounter;
        if (index == model.none) return error.InvalidBossCalendar;
        const cfg = &t.encounters.items[index];
        if (cfg.family() != family or cfg.elite != elite) return error.InvalidBossCalendar;
        stage.* = .{ .number = try source.read(u32, "number"), .deadline = try source.read(u32, "deadline"), .layer = layer };
    }
    return stages;
}

pub fn validate(inputs: *const model.Inputs) !void {
    const stages = inputs.boss_stages;
    if (stages.len > rounds.len) return error.InvalidBossCalendar;
    var previous: u32 = 0;
    var prior: ?*const spec.Spec = null;
    for (stages) |stage| {
        if (stage.layer >= inputs.layers.len or stage.number <= previous or stage.deadline < stage.number or stage.deadline >= stage.number +| 20) return error.InvalidBossCalendar;
        const index = inputs.layers[stage.layer].encounter;
        if (index >= inputs.encounters.len) return error.InvalidBossCalendar;
        const cfg = &inputs.encounters[index];
        if (!cfg.family().main() or cfg.tier == 0 or cfg.tier > rounds.len or rounds[cfg.tier - 1] + 1 != stage.number) return error.InvalidBossCalendar;
        if (prior) |p| if (cfg.tier != p.tier + 1 or cfg.family() != p.family() or cfg.elite != p.elite) return error.InvalidBossCalendar;
        prior = cfg;
        previous = stage.deadline;
    }
}

pub fn stageAt(stages: []const Stage, n: u32) ?Stage {
    for (stages) |s| if (s.number == n) return s;
    return null;
}

// PreBloonSpawn can switch the active route. Signal it before the paths
// are bound. A boss uses emission index 0 on its own route and does not
// consume an ordinary wave spawn or change the ordinary lane rotation.
pub fn signal(m: *Match, stage: Stage) void {
    if (m.maps.events.len == 0) return;
    const events = @import("../maps/map_events.zig");
    events.notify(m, .{ .kind = .boss, .number = stage.number });
    if (m.data().setup.layers[stage.layer].moab) events.notify(m, .{ .kind = .moab, .number = stage.number });
}

// Spawner.StartRound (12b4cb0), BossBloonManager.SpawnBoss (128b4b0).
// Spawn immediately at the round boundary, with spawnRound = -1.
pub fn start(m: *Match, stage: Stage) !void {
    const w = &m.world.?;
    if (w.boss.event.current != model.none) return error.BossAlreadyActive;
    if (w.bloons.items.len >= model.max_entities) return error.TooManyBloons;
    const layer = w.data.layers[stage.layer];
    const index = w.bloons.items.len;
    const path = m.data().split.bossLane(w.data.paths, layer.moab);
    var b = Bloon.spawn(w, .{ .frame = w.frame, .path = path, .layer = stage.layer, .hp = layer.hp });
    b.wave = model.none;
    try w.bloons.append(w.alloc, b);
    try w.onSpawn(index);
    w.boss.event.current = w.bloons.items[index].encounter;
    w.boss.event.deadline = stage.deadline;
    w.boss.event.final = stage.number == w.data.boss_stages[w.data.boss_stages.len - 1].number;
    try m.harvest(w);
    if (w.rebind) m.dirty = true;
}

pub const Event = struct {
    current: u32 = model.none,
    deadline: u32 = 0,
    final: bool = false,
    won: bool = false,
    blocked_until: u32 = 0,
};

// SpawnDeathAnim.LayersExhaused (1362dc0) blocks the current round until
// the death animation completes. Only the final destruction stops pending
// round emissions (BossBloonManager.BloonDestroyed, 1289690).
pub fn death(w: *World, b: *const Bloon, frames: u32) void {
    const e = &w.boss.event;
    if (e.current == b.encounter or w.data.boss_stages.len == 0)
        e.blocked_until = @max(e.blocked_until, w.clock +| frames +| 1);
}

pub fn update(w: *World) void {
    const e = &w.boss.event;
    if (e.blocked_until == 0 or w.clock < e.blocked_until) return;
    e.blocked_until = 0;
    if (e.current == model.none) return;
    e.current = model.none;
    if (e.final) {
        w.cursor = w.data.schedule.len;
        e.won = true;
    }
}

pub fn cleared(w: *const World) bool {
    if (w.boss.event.blocked_until != 0) return false;
    if (w.data.boss_stages.len == 0) return w.bloons.items.len == 0 and w.boss.batches.items.len == 0;
    // Generated bosses and their descendants are not part of roundData.
    // Blimps belonging to the ordinary wave still hold its end boundary.
    for (w.bloons.items) |b| if (b.wave != model.none and b.hp != 0) return false;
    return true;
}

// OnRoundEnd (128a6b0) checks the deadline even when the boss has not
// leaked. The final window is nineteen rounds past its spawn round.
pub fn expired(w: *World, round: u32) bool {
    const event = &w.boss.event;
    if (event.current == model.none or event.deadline > round) return false;
    w.boss.failed = true;
    w.lives = 0;
    return true;
}
