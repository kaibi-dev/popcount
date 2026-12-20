const none = @import("../../catalog/model.zig").none;
const Input = @import("../../catalog/types/economy.zig").Input;
const Pickup = @import("../../catalog/types/economy.zig").Pickup;
const Loan = @import("../../catalog/types/economy.zig").Loan;
const Balance = @import("../../catalog/types/economy.zig").Balance;
const max_entities = @import("../../catalog/model.zig").max_entities;
const World = @import("../world.zig").World;
const std = @import("std");
pub const power_owner: i64 = -3;

// Tower.AddPoppedCash (d08c40) accumulates in float across weapons.
// Simulation.UpdateStagedCash (bfc570) widens each tower subtotal before
// applying the shared cash transform once at the end of processing.
pub const Staged = struct {
    const Entry = struct { owner: i64, amount: f32 };
    entries: std.ArrayList(Entry) = .empty,

    pub fn add(self: *Staged, alloc: std.mem.Allocator, owner: i64, amount: f32) !void {
        for (self.entries.items) |*entry| {
            if (entry.owner != owner) continue;
            entry.amount += amount;
            return;
        }
        try self.entries.append(alloc, .{ .owner = owner, .amount = amount });
    }

    pub fn take(self: *Staged) f64 {
        var total: f64 = 0;
        for (self.entries.items) |entry| total += entry.amount;
        self.entries.clearRetainingCapacity();
        return total;
    }
};

pub const Economy = struct {
    pub const Production = struct { account: usize, slot: u32, bonus: f32 };
    pub const Provider = struct { owner: i64, earned: f32 };
    pub const CashIncrease = struct { target: i64, source: *Provider, multiplier: f32 };
    increases: []CashIncrease = &.{},
    production: []const Production = &.{},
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
            if (p.drop == null and p.trap == null and (p.farm >= input.farms.len or input.farms[p.farm].bank != null)) return error.InvalidPickup;
        }
        var result = Economy{ .balances = try alloc.dupe(Balance, input.balances), .loans = try alloc.dupe(Loan, input.loans) };
        try result.pickups.appendSlice(alloc, input.pickups);
        return result;
    }

    pub fn pop(self: *Economy, world: *World, slot: u32, amount: f32) !void {
        return self.creditPop(world, slot, false, none, amount);
    }

    // CashIncrease.OnBloonDamaged (1030eb0) pays each support provider
    // separately, outside the damaging tower's staged pop subtotal.
    pub fn increase(self: *Economy, world: *World, slot: u32, paid: u32) void {
        const weapon = world.data.weapons[slot];
        if (weapon.sold or paid == 0) return;
        for (self.increases) |*bonus| {
            if (bonus.target != weapon.owner) continue;
            const extra = @as(f32, @floatFromInt(paid)) * world.data.pop_income * bonus.multiplier * world.data.economy.multiplier;
            self.receive(world, extra);
            bonus.source.earned += extra;
        }
    }

    pub fn creditPop(self: *Economy, world: *World, slot: u32, spirit: bool, sentry: u32, amount: f32) !void {
        if (amount == 0) return;
        const weapon = world.data.weapons[slot];
        if (!self.staging or weapon.sold or weapon.owner == 0 or weapon.owner == power_owner) return self.receive(world, amount);
        // Carrier planes and orbiting children forward damage credit to their
        // parent, but each child tower owns a separate Tower.AddPoppedCash
        // (d08c40) float subtotal during Simulation.UpdateStagedCash (bfc570).
        const air = weapon.air;
        const owner = if (sentry != none)
            -0x300000000 - @as(i64, sentry)
        else if (world.cycles[slot].plane) |plane|
            plane.key
        else if (weapon.orbit != null and world.magus != null and world.magus.?.owner == weapon.owner)
            -0x200000000 - weapon.owner
        else if (air != none and world.cycles[slot].companion.born != null)
            -1 - @as(i64, air)
        else if (spirit or (world.cycles[slot].companion.born != null and weapon.orbit != null))
            -0x100000000 - @as(i64, slot)
        else if (air < world.data.aircraft.len and world.data.aircraft[air].circle != null)
            -1 - @as(i64, air)
        else
            weapon.owner;
        try self.staged.add(world.alloc, owner, amount);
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
};
