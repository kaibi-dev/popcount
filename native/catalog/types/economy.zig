const Stream = @import("../../core/random.zig").Stream;
const Arrival = @import("flight.zig").Arrival;
const Vec = @import("../../core/track.zig").Vec;
const std = @import("std");

pub const Bank = struct {
    capacity: f32,
    interest: f32,
    auto: bool,
    deposit: f32 = 0,

    // BankDeposits.GetDepositAmount truncates the fraction before checking
    // available funds. The final unit can fill the remaining space.
    pub fn available(b: Bank, balance: f32, cash: f64) f32 {
        const space = b.capacity - balance;
        const part = @trunc(space * b.deposit);
        const amount = @min(if (part == 0) space else part, @as(f32, @floatCast(cash)));
        return if (b.deposit > 0 and amount >= 1) amount else 0;
    }
};

pub const Farm = struct {
    count: u32,
    interval: u32,
    radius: [2]f32,
    border: f32,
    low: f32,
    high: f32,
    bonus: f32,
    salvage: f32,
    eject: f32,
    bank: ?Bank = null,
    arrival: ?Arrival = null,
    delay: u32 = 0,
    duration: u32 = 0,
    collect: f32 = 0,

    // EmissionsPerRoundFilter.Process converts back to an integer after adding the start.
    pub fn due(farm: Farm, first: u32, duration: u32, index: u32) u32 {
        if (farm.count == 1) return first + duration / 2;
        const step = @as(f32, @floatFromInt(duration)) / @as(f32, @floatFromInt(farm.count - 1));
        const base: f32 = @floatFromInt(first);
        return @intFromFloat(base + @as(f32, @floatFromInt(index)) * step);
    }

    pub fn randomPosition(bounds: [2]f32, border: f32, pos: Vec, rng: *Stream) ?Vec {
        for (0..100) |_| {
            const radius = roll(rng, bounds[0], bounds[1]);
            const angle: f32 = @floatCast(rng.double() * @as(f32, std.math.tau));
            const dir = Vec{ .x = @floatCast(@cos(@as(f64, angle))), .y = @floatCast(@sin(@as(f64, angle))) };
            const p = pos.add(dir.scaled(radius));
            if (@abs(p.x) <= 150 - border and @abs(p.y) <= 116 - border) return p;
        }
        return null;
    }

    pub fn roll(rng: *Stream, lo: f32, hi: f32) f32 {
        return @floatCast(@as(f64, lo) + rng.double() * @as(f64, hi - lo));
    }

    // Cash.RollAmount scales both endpoints before sampling. SendToBank uses high directly.
    pub fn amount(farm: Farm, rng: *Stream) f32 {
        const lo = farm.low * (1 + farm.bonus);
        const hi = farm.high * (1 + farm.bonus);
        return if (lo == hi or farm.bank != null) hi else roll(rng, lo, hi);
    }
};

pub const Account = struct {
    owner: i64,
    pos: Vec,
    z: f32,
    farm: ?u32,
    income: f32,
    central: f32,
    round_cash: f32,
    round_lives: f32,
    camo: ?Collector.Camo = null,
    banker: ?Collector.Banker = null,
    regrow: u32 = 0,
    peel_duration: u32 = 0,
    regen: f32 = 0,
    regen_cap: f32 = 0,
    crates: ?Crates = null,
};

pub const Crates = struct {
    count: u32,
    value: f32,

    pub fn apply(c: Crates, farm: *Farm) void {
        farm.count = c.count;
        farm.low = c.value;
        farm.high = c.value;
    }
};

pub const Balance = struct {
    next: u32,
    ready: u32,
    cash: f32,
    interest_from: f32,
    deposited: f32 = 0,
    peels: u32 = 0,
    camo_count: u32 = 0,
    regrows: u32 = 0,
    earned: f64 = 0,
};

pub const Loan = struct {
    owner: i64,
    amount: f32,
    rate: f32,
    collected: f32,
};

pub const Collector = struct {
    center: Vec,
    radius: f32,
    owner: i64 = -1,
    rules: Rules = .{},
    camo_only: bool = false,
    pub const Rules = struct { collect: f32 = 10, lerp: f32 = 0.25, wait: u32 = 0, count: bool = false, radius: f32 = 0 };
    pub const Camo = struct { rules: Rules, amount: f32, count: u32, farms: u32, delay: u32, duration: u32, velocity: f32 };
    pub const Banker = struct { base: f32, step: f32, max: u32, deposit: f32, increment: f32, cap: f32 };
    pub const Farmer = struct {
        peels: u32 = 0,
        camo: ?Camo = null,
        regrow: u32 = 0,
        bureau: bool = false,
        peel_duration: u32 = 0,
        bank: ?Banker = null,
    };
};

pub const Pickup = struct {
    projectile: ?struct { id: u32, model: @import("weapons.zig").Trap.Full } = null,
    drop: ?@import("income.zig").Resupply.Flight = null,
    trap: ?@import("weapons.zig").Trap.Collection = null,
    owner: i64,
    farm: u32,
    value: f32,
    start: Vec,
    end: Vec,
    start_z: f32,
    end_z: f32,
    duration: f32,
    pos: Vec,
    age: u32 = 0,
    target: ?Vec = null,
    seeking: u32 = 0,
    collected_by: i64 = -1,
    camo: bool = false,
    regrow: u32 = 0,
    growing: u32 = 0,
};

pub const Input = struct {
    max_lives: f32 = 5000,
    first: u32 = 0,
    duration: u32 = 0,
    multiplier: f32 = 1,
    reward: f64 = 0,
    cursor: ?Vec = null,
    collectors: []const Collector = &.{},
    farms: []const Farm = &.{},
    accounts: []const Account = &.{},
    banks: []const u32 = &.{},
    balances: []const Balance = &.{},
    loans: []const Loan = &.{},
    pickups: []const Pickup = &.{},
};
