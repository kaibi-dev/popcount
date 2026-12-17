//! Magus Perfectus uses its own graveyard, separate from ordinary necromancers.
//! One state controls both the tower and its orbiting phoenix.
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const World = @import("../sim/world.zig").World;
const Shot = @import("../combat/projectile.zig").Shot;

pub const Config = struct { capacity: u32, threshold: f32, rate: f32 };
pub const Mode = enum { Consuming, Generating, DrainingOverTime };
pub const Gate = enum { any, Consuming, Generating, DrainingOverTime, phoenix };
pub const Zombie = struct { cost: u32, shot: u32 };
pub const Rebirth = struct { duration: u32, cost: u32, limit: u32, zombie: u32, explosion: u32 };
pub const Split = struct { count: u32, spacing: f32 };

pub const State = struct {
    owner: i64,
    config: *const Config,
    mana: u32,
    mode: Mode = .Consuming,
    drain: u32 = 0,
    next: u32 = 0,
    phoenix_until: u32 = 0,

    pub fn init(id: i64, cfg: *const Config) State {
        // Initialise (10653e0) seeds the pool with maxManaStoredInGraveyard.
        return .{ .owner = id, .config = cfg, .mana = cfg.capacity };
    }

    pub fn observation(s: *const State) struct { mana: u32, capacity: u32, mode: Mode, nextDrain: u32, phoenixUntil: u32 } {
        return .{ .mana = s.mana, .capacity = s.config.capacity, .mode = s.mode, .nextDrain = s.next, .phoenixUntil = s.phoenix_until };
    }

    pub fn toggle(s: *State) !void {
        s.mode = switch (s.mode) {
            .Generating => .Consuming,
            .Consuming => .Generating,
            .DrainingOverTime => return error.AbilityUnavailable,
        };
    }

    pub fn permits(s: *const State, gate: Gate, clock: u32) bool {
        return switch (gate) {
            .any => true,
            .Consuming => s.mode == .Consuming,
            .Generating => s.mode == .Generating,
            .DrainingOverTime => s.mode == .DrainingOverTime,
            .phoenix => s.mode == .Consuming and clock >= s.phoenix_until,
        };
    }

    pub fn rate(s: *const State) f32 {
        const ratio = @as(f32, @floatFromInt(s.mana)) / @as(f32, @floatFromInt(s.config.capacity));
        return if (ratio >= s.config.threshold) s.config.rate else 1;
    }

    // ConsumeMana (1064930) switches modes on insufficient funds. An
    // overdrawn zombie cost does not remove the mana that was left.
    pub fn spend(s: *State, cost: u32) bool {
        if (cost > s.mana) {
            s.mode = .Generating;
            return false;
        }
        s.mana -= cost;
        return true;
    }

    pub fn fired(s: *State, change: i32) void {
        if (change > 0) {
            s.mana = @min(s.config.capacity, s.mana +| @as(u32, @intCast(change)));
        } else if (change < 0) _ = s.spend(@abs(change));
    }

    pub fn advance(s: *State, clock: u32) void {
        // Process (1065e50). ArcaneMetamorphosis.Process (1147e70)
        // deducts one second of mana at each deadline.
        if (s.mode == .DrainingOverTime and clock >= s.next) {
            if (s.mana < s.drain) {
                s.mode = .Consuming;
                s.next = 0;
            } else {
                s.mana -= s.drain;
                s.next +|= 60;
            }
        }
        if (s.mode == .Consuming and s.mana == 0) s.mode = .Generating;
        if (s.mode == .Generating and s.mana == s.config.capacity) s.mode = .Consuming;
    }

    pub fn morph(s: *State, clock: u32, cost: u32) void {
        s.mode = .DrainingOverTime;
        s.next = clock +| 60;
        s.drain = cost;
    }

    pub fn rebirth(s: *State, w: *World, slot: u32, q: Rebirth, reach: f32) !void {
        const src = w.data.weapons[slot];
        var spent = s.mana;
        s.mana = 0;
        s.phoenix_until = w.clock +| q.duration;
        try @import("frost.zig").emit(w, slot, q.explosion, src.pos, src.height);
        try @import("supply.zig").segments(w, &w.scatter, src.pos, reach, null);
        const spots = w.scatter.items;
        if (spots.len != 0) for (0..q.limit) |_| {
            // SpawnZombieZOMGs (1180fa0) uses a strict comparison.
            if (spent <= q.cost) break;
            spent -= q.cost;
            const spot = spots[w.rng.between(0, @intCast(spots.len))];
            try emit(w, slot, q.zombie, spot.path, spot.center, &.{});
        };
        try w.flush();
    }
};

pub fn emit(w: *World, slot: u32, attack: u32, lane: u32, distance: f32, hits: []const u32) !void {
    const a = w.attack(attack);
    const path = w.data.paths[lane];
    const cache = w.caches[lane];
    const d = @max(0, @min(distance, path.length));
    const pos = path.point(cache, d);
    var shot = Shot{
        .id = w.next_shot,
        .weapon = slot,
        .attack = attack,
        .pos = pos,
        .origin = pos,
        .dir = .{ .y = 1 },
        .ttl = a.lifetime,
        .pierce = a.pierce,
        .step = a.step,
        .radius = a.radius,
        .height = cache.height(d),
        .motion = .{ .rail = .{ .path = lane, .distance = d, .offset = .{}, .dz = 0, .reverse = true } },
    };
    if (hits.len != 0) try shot.hits.appendSlice(w.alloc, hits);
    // Splits and kills run while World.projectiles holds a pointer
    // into shots. Growing that list here would invalidate the source
    // whenever a branch happened to have a different spare capacity.
    if (w.created.items.len >= model.max_entities) return error.TooManyProjectiles;
    try w.queueShot(shot);
    w.next_shot += 1;
}

pub fn split(w: *World, parent: *const Shot, t: model.Trigger, q: Split) !void {
    const rail = parent.motion.rail orelse return;
    const origin = rail.distance - @as(f32, @floatFromInt(q.count - 1)) * q.spacing * 0.5;
    for (0..q.count) |i| {
        try emit(w, parent.weapon, t.child, rail.path, origin + q.spacing * @as(f32, @floatFromInt(i)), if (t.pass_hits) parent.hits.items else &.{});
    }
}
