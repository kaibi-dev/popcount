const Gate = @import("../../catalog/types/weapons.zig").Magus.Gate;
const Config = @import("../../catalog/types/weapons.zig").Magus.Config;

pub const Mode = enum { Consuming, Generating, DrainingOverTime };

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
};
