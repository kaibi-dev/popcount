//! Production, collection, bank interest and cash transforms.
//! Tower IDs remain valid for loose pickups even after the tower is sold.
const std = @import("std");
const Vec = @import("../core/track.zig").Vec;
const Arrival = @import("../combat/flight.zig").Arrival;
const World = @import("../sim/world.zig").World;
const Stream = @import("../core/random.zig").Stream;
const max_entities = @import("../catalog/model.zig").max_entities;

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

    fn roll(rng: *Stream, lo: f32, hi: f32) f32 {
        return @floatCast(@as(f64, lo) + rng.double() * @as(f64, hi - lo));
    }

    // Cash.RollAmount scales both endpoints before sampling. SendToBank uses high directly.
    fn amount(farm: Farm, rng: *Stream) f32 {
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
    projectile: ?struct { id: u32, model: @import("../towers/trap.zig").Full } = null,
    drop: ?@import("resupply.zig").Flight = null,
    trap: ?@import("../towers/trap.zig").Collection = null,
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

    fn advance(p: *Pickup, input: *const Input) ?f32 {
        if (p.growing > 0) {
            p.growing -= 1;
            if (p.growing == 0) {
                p.regrow = 0;
                p.age = 0;
                p.target = null;
                p.seeking = 0;
                p.collected_by = -1;
                p.start = p.pos;
                p.end = p.pos;
                p.duration = 0;
                const farm = input.farms[p.farm];
                p.trap = .{ .delay = 60, .duration = farm.duration, .collect = farm.collect, .salvage = farm.salvage };
            }
            return null;
        }
        const rules = if (p.drop) |drop| drop.pickup else p.trap orelse blk: {
            const farm = &input.farms[p.farm];
            break :blk @import("../towers/trap.zig").Collection{ .delay = farm.delay, .duration = farm.duration, .collect = farm.collect, .salvage = farm.salvage };
        };
        p.age += 1;
        if (p.target == null) {
            const t = if (p.duration > 0) @as(f32, @floatFromInt(p.age)) * (1.0 / 60.0) / p.duration else 1;
            if (p.seeking == 0 and p.drop == null and p.trap == null) p.pos = p.start.add(p.end.sub(p.start).scaled(input.farms[p.farm].arrival.?.progress(t)));
            if (p.seeking == 0 and p.trap != null and p.duration > 0) p.pos = p.start.add(p.end.sub(p.start).scaled(@min(1, t)));
            // CollectCashZone.Process (1034600) checks the pickup delay
            // before starting attraction. The collector is selected again
            // each frame so removal cannot keep pulling a loose pickup.
            if (p.age >= rules.delay) {
                if (!p.camo) if (input.cursor) |cursor| {
                    if (@sqrt(p.pos.sub(cursor).len2()) < rules.collect) p.target = cursor;
                };
                if (p.target == null) for (input.collectors) |collector| {
                    if (collector.camo_only != p.camo or p.age < collector.rules.wait) continue;
                    const diff = collector.center.sub(p.pos);
                    const distance = @sqrt(diff.len2());
                    if (distance < collector.rules.collect) {
                        if (collector.rules.count) p.collected_by = collector.owner;
                        return p.value;
                    }
                    if (distance >= collector.radius) continue;
                    p.pos = p.pos.add(diff.scaled(collector.rules.lerp));
                    p.seeking = 1;
                    break;
                };
            }
        }
        if (p.target) |target| {
            p.seeking += 1;
            const diff = target.sub(p.pos);
            if (@sqrt(diff.len2()) < 10 or p.seeking >= 120) return p.value;
            p.pos = p.pos.add(diff.scaled(0.25));
        }
        return if (p.age >= rules.duration) p.value * rules.salvage else null;
    }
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

// Tower.AddPoppedCash (d08c40) accumulates in float across weapons.
// Simulation.UpdateStagedCash (bfc570) widens each tower subtotal before
// applying the shared cash transform once at the end of processing.
const Staged = struct {
    const Entry = struct { owner: i64, amount: f32 };
    entries: std.ArrayList(Entry) = .empty,

    fn add(self: *Staged, alloc: std.mem.Allocator, owner: i64, amount: f32) !void {
        for (self.entries.items) |*entry| {
            if (entry.owner != owner) continue;
            entry.amount += amount;
            return;
        }
        try self.entries.append(alloc, .{ .owner = owner, .amount = amount });
    }

    fn take(self: *Staged) f64 {
        var total: f64 = 0;
        for (self.entries.items) |entry| total += entry.amount;
        self.entries.clearRetainingCapacity();
        return total;
    }
};

test "round pop cash per tower and clear it between ticks" {
    var staged = Staged{};
    defer staged.entries.deinit(std.testing.allocator);
    try staged.add(std.testing.allocator, 1, 0.2);
    try staged.add(std.testing.allocator, 2, 0.2);
    try staged.add(std.testing.allocator, 1, 0.4);
    try std.testing.expectEqual(@as(f64, @as(f32, 0.6)) + @as(f32, 0.2), staged.take());
    try std.testing.expectEqual(@as(f64, 0), staged.take());
}

pub const Economy = struct {
    staging: bool = false,
    staged: Staged = .{},
    balances: []Balance,
    loans: []Loan,
    pickups: std.ArrayList(Pickup) = .empty,

    pub fn init(alloc: std.mem.Allocator, input: *const Input) !Economy {
        if (input.balances.len != input.accounts.len or input.first > 0x7fffffff or
            input.duration > 0x7fffffff or input.pickups.len > max_entities) return error.InvalidEconomy;
        for (input.accounts) |a| if (a.farm) |id| {
            if (id >= input.farms.len) return error.InvalidAccount;
        };
        for (input.banks) |id| {
            if (id >= input.accounts.len or input.farms[input.accounts[id].farm orelse return error.InvalidBank].bank == null) return error.InvalidBank;
        }
        for (input.farms) |farm| if (farm.arrival) |arrival| {
            if (arrival.samples.len < 2) return error.InvalidPickup;
        };
        for (input.pickups) |p| {
            if (p.drop == null and p.trap == null and (p.farm >= input.farms.len or input.farms[p.farm].arrival == null)) return error.InvalidPickup;
        }
        var result = Economy{ .balances = try alloc.dupe(Balance, input.balances), .loans = try alloc.dupe(Loan, input.loans) };
        try result.pickups.appendSlice(alloc, input.pickups);
        return result;
    }

    pub fn pop(self: *Economy, world: *World, slot: u32, amount: f32) !void {
        if (amount == 0) return;
        const weapon = world.data.weapons[slot];
        if (!self.staging or weapon.sold or weapon.owner == 0) return self.receive(world, amount);
        try self.staged.add(world.alloc, weapon.owner, amount);
    }

    pub fn settle(self: *Economy, world: *World) void {
        self.staging = false;
        const total = self.staged.take();
        if (total > 0) self.receive(world, total);
    }

    // ImfLoanCollection.AddCashTransform uses single precision for repayments
    // and double precision for the running cash value. Preserve issuance order.
    pub fn receive(self: *Economy, world: *World, amount: f64) void {
        world.cash += self.transform(amount);
    }

    pub fn transform(self: *Economy, amount: f64) f64 {
        var remaining = amount;
        if (remaining > 0 and self.loans.len != 0) {
            var open: usize = 0;
            for (self.loans) |loan| {
                const pay = @as(f32, @floatCast(remaining)) * loan.rate;
                const collected = loan.collected + pay;
                if (collected >= loan.amount) {
                    remaining -= loan.amount - loan.collected;
                } else {
                    self.loans[open] = loan;
                    self.loans[open].collected = collected;
                    open += 1;
                    remaining -= pay;
                }
            }
            self.loans.len = open;
        }
        return remaining;
    }

    pub fn credit(self: *Economy, world: *World, owner: i64, value: f32) void {
        if (value <= 0) return;
        const input = &world.data.economy;
        const amount = value * input.multiplier;
        for (input.accounts, self.balances) |a, *b| {
            if (a.owner == owner) {
                b.earned += amount;
                break;
            }
        }
        self.receive(world, amount);
    }

    pub fn hasDrops(self: *const Economy) bool {
        for (self.pickups.items) |p| if (p.drop != null) return true;
        return false;
    }

    pub fn collect(self: *Economy, world: *World, idle: bool) void {
        var count: usize = 0;
        for (self.pickups.items) |*p| {
            if (p.drop) |*delivery| {
                if (delivery.wait != 0) {
                    delivery.wait -= 1;
                    if (delivery.wait == 0) world.next_shot += 1;
                    self.pickups.items[count] = p.*;
                    count += 1;
                    continue;
                }
            } else if (idle) {
                self.pickups.items[count] = p.*;
                count += 1;
                continue;
            }
            if (p.advance(&world.data.economy)) |payment| {
                // Full pickups expire on their own process turn, after the
                // weapon has counted them in FilterEmission (fa15f0).
                // Collection runs earlier here, so retain that final delay.
                if (p.projectile != null) {
                    for (world.data.weapons[0..world.data.firing], 0..) |weapon, slot| {
                        if (weapon.owner != p.owner) continue;
                        const trap = world.attack(weapon.attack).trap orelse continue;
                        if (trap.full == null) continue;
                        world.cycles[slot].limited_until = world.tick +| trap.cooldown;
                    }
                }
                // Cash.Pickup (fbf2c0), Simulation.AddCash (bee580). The
                // power cash model sets noTransformCash and isDoubleable=false.
                if (p.owner == @import("../powers/power_inventory.zig").owner) {
                    world.cash += payment;
                } else if (p.drop != null and p.drop.?.lives) {
                    if (payment > 0) addLives(world, payment);
                } else self.credit(world, p.owner, payment);
                if (p.collected_by >= 0 and p.collected_by != p.owner) {
                    for (world.data.economy.accounts, self.balances) |a, *b| if (a.owner == p.collected_by) {
                        b.earned += if (p.owner == @import("../powers/power_inventory.zig").owner) payment else payment * world.data.economy.multiplier;
                        for (world.data.weapons[0..world.data.firing]) |w| if (w.owner == a.owner and w.peels != 0) {
                            b.peels +|= 1;
                            break;
                        };
                        break;
                    };
                }
                // RegrowBananasWeaponBehavior.GetProjectile (f8f660):
                // pickup creates a peel, expiry restores a single banana.
                if (p.regrow != 0 and (p.collected_by >= 0 or p.target != null)) {
                    p.growing = p.regrow;
                    self.pickups.items[count] = p.*;
                    count += 1;
                }
            } else {
                self.pickups.items[count] = p.*;
                count += 1;
            }
        }
        self.pickups.items.len = count;
    }

    pub fn advance(self: *Economy, world: *World) !void {
        self.collect(world, false);
        const input = &world.data.economy;
        for (input.accounts, self.balances) |a, *b| {
            const index = a.farm orelse continue;
            var farm = input.farms[index];
            if (a.crates) |c| c.apply(&farm);
            if (a.camo) |bonus| if (b.camo_count < bonus.count and world.tick >= input.first + input.duration / 2) {
                const pos = Farm.randomPosition(farm.radius, farm.border, a.pos, &world.rng) orelse continue;
                if (self.pickups.items.len >= max_entities) return error.TooManyPickups;
                b.camo_count += 1;
                try self.pickups.append(world.alloc, .{
                    .owner = a.owner,
                    .farm = index,
                    .value = bonus.amount * a.income,
                    .start = a.pos,
                    .pos = a.pos,
                    .end = pos,
                    .start_z = a.z + farm.eject,
                    .end_z = world.data.terrain.elevation(pos),
                    .duration = @sqrt(a.pos.sub(pos).len2()) / bonus.velocity,
                    .camo = true,
                    .trap = .{ .delay = bonus.delay, .duration = bonus.duration, .collect = bonus.rules.collect, .salvage = 1 },
                });
            };
            if (farm.bank) |bank| if (a.banker != null) try @import("farmer.zig").collect(world, a, b, bank);
            if (b.next >= farm.count or world.tick < b.ready or world.tick < farm.due(input.first, input.duration, b.next)) continue;
            const pos = Farm.randomPosition(farm.radius, farm.border, a.pos, &world.rng) orelse continue;
            b.next += 1;
            b.ready = world.tick + farm.interval;
            // ModifyAllCash changes CashModel.maximum before SendToBank.Emit.
            if (farm.bank != null) farm.high *= input.multiplier;
            const value = farm.amount(&world.rng) * a.income * a.central;
            if (farm.bank) |bank| {
                b.cash = @min(bank.capacity, b.cash + value);
                b.interest_from += value;
            } else if (farm.arrival) |arrival| {
                if (self.pickups.items.len >= max_entities) return error.TooManyPickups;
                const z = world.data.terrain.elevation(pos);
                const start_z = a.z + farm.eject;
                if (a.regrow > 0) b.regrows += 1;
                const peel = a.regrow > 0 and b.regrows >= a.regrow;
                if (peel) b.regrows -= a.regrow;
                try self.pickups.append(world.alloc, .{
                    .regrow = if (peel) a.peel_duration else 0,
                    .owner = a.owner,
                    .farm = index,
                    .value = value,
                    .start = a.pos,
                    .pos = a.pos,
                    .end = pos,
                    .start_z = start_z,
                    .end_z = z,
                    .duration = arrival.duration(pos.sub(a.pos), z - start_z),
                });
            } else self.credit(world, a.owner, value * farm.salvage);
        }
    }

    pub fn addLives(world: *World, amount: f32) void {
        // GameModel..ctor, Simulation.set_Health. Apply the soft cap only
        // to the part of this addition which carries health above 1000.
        const before: f32 = @floatCast(world.lives);
        var value = before + amount;
        if (value > 1000) {
            const start = @max(before, 1000);
            value = start + @ceil((value - start) * 0.05);
        }
        world.lives = @min(world.data.economy.max_lives, value);
    }

    pub fn finish(self: *Economy, world: *World) void {
        const input = &world.data.economy;
        for (input.banks) |index| {
            const a = input.accounts[index];
            const bank = input.farms[a.farm.?].bank.?;
            const b = &self.balances[index];
            b.cash = @min(bank.capacity, b.cash + b.interest_from * bank.interest);
            if (bank.auto and b.cash >= bank.capacity) {
                const gain = b.cash - b.deposited;
                b.earned += gain;
                self.receive(world, b.deposited);
                self.receive(world, gain);
                b.deposited = 0;
                b.cash = 0;
            }
            b.interest_from = b.cash;
        }
        for (input.accounts) |a| {
            self.credit(world, a.owner, a.round_cash * a.income);
            if (a.round_lives != 0) addLives(world, a.round_lives);
            if (a.regen > 0 and world.lives < a.regen_cap)
                addLives(world, @min(a.regen, a.regen_cap - @as(f32, @floatCast(world.lives))));
        }
        for (world.scrappers, world.data.scrappers) |*s, *spec| s.finish(world, spec);
        self.receive(world, input.reward);
    }
};
