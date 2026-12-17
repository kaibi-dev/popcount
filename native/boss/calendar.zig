//! BossGameData.DefaultSpawnRounds is a static initializer (dabc40).
//! Metadata field reference 36 resolves to field 73454, an int[5] at
//! global-metadata.dat + 11446208 in build 27219645. Round numbers are
//! zero-based there and one-based everywhere in the public interface.
const specs = @import("../catalog/types/calendar.zig");
const model = @import("../catalog/model.zig");
const Match = @import("../sim/match.zig").Match;
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
pub const rounds = specs.rounds;
pub const last = specs.last;
pub const Stage = specs.Stage;
pub const resolve = specs.resolve;
pub const validate = specs.validate;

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
    var b = @import("../bloons/bloon.zig").spawn(w, .{ .frame = w.frame, .path = path, .layer = stage.layer, .hp = layer.hp });
    b.wave = model.none;
    try w.bloons.append(w.alloc, b);
    try @import("../sim/round.zig").onSpawn(w, index);
    w.boss.event.current = w.bloons.items[index].encounter;
    w.boss.event.deadline = stage.deadline;
    w.boss.event.final = stage.number == w.data.boss_stages[w.data.boss_stages.len - 1].number;
    try m.harvest(w);
    if (w.rebind) m.dirty = true;
}

pub const Event = @import("../sim/state/boss.zig").Event;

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
