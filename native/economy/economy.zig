//! Production, collection, bank interest and cash transforms.
//! Tower IDs remain valid for loose pickups even after the tower is sold.
const std = @import("std");
const specs = @import("../catalog/types/economy.zig");
const World = @import("../sim/world.zig").World;
const max_entities = @import("../catalog/model.zig").max_entities;
pub const Bank = specs.Bank;
pub const Farm = specs.Farm;
pub const Account = specs.Account;
pub const Crates = specs.Crates;
pub const Balance = specs.Balance;
pub const Loan = specs.Loan;
pub const Collector = specs.Collector;
pub const Pickup = specs.Pickup;

fn advancePickup(p: *Pickup, input: *const Input) ?f32 {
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

pub const Input = specs.Input;
const Staged = @import("../sim/state/economy.zig").Staged;

test "round pop cash per tower and clear it between ticks" {
    var staged = Staged{};
    defer staged.entries.deinit(std.testing.allocator);
    try staged.add(std.testing.allocator, 1, 0.2);
    try staged.add(std.testing.allocator, 2, 0.2);
    try staged.add(std.testing.allocator, 1, 0.4);
    try std.testing.expectEqual(@as(f64, @as(f32, 0.6)) + @as(f32, 0.2), staged.take());
    try std.testing.expectEqual(@as(f64, 0), staged.take());
}

pub const Economy = @import("../sim/state/economy.zig").Economy;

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
        if (advancePickup(p, &world.data.economy)) |payment| {
            // Full pickups expire on their own process turn, after the
            // weapon has counted them in FilterEmission (fa15f0).
            // Collection runs earlier here, so retain that final delay.
            if (p.projectile != null) {
                for (world.data.weapons[0..world.data.firing], 0..) |weapon, slot| {
                    if (weapon.owner != p.owner) continue;
                    const trap = world.attack(weapon.attack).get(.trap) orelse continue;
                    if (trap.full == null) continue;
                    world.cycles[slot].limited_until = world.tick +| trap.cooldown;
                }
            }
            // Cash.Pickup (fbf2c0), Simulation.AddCash (bee580). The
            // power cash model sets noTransformCash and isDoubleable=false.
            if (p.owner == @import("../powers/power_inventory.zig").owner) {
                world.cash += payment;
            } else if (p.drop != null and p.drop.?.lives) {
                if (payment > 0) Economy.addLives(world, payment);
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
    collect(self, world, false);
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
        if (a.round_lives != 0) Economy.addLives(world, a.round_lives);
        if (a.regen > 0 and world.lives < a.regen_cap)
            Economy.addLives(world, @min(a.regen, a.regen_cap - @as(f32, @floatCast(world.lives))));
    }
    for (world.scrappers, world.data.scrappers) |*s, *spec| @import("../towers/scrapper.zig").finish(s, world, spec);
    self.receive(world, input.reward);
}
