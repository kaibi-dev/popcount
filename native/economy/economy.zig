//! Production, collection, bank interest and cash transforms.
//! Tower IDs remain valid for loose pickups even after the tower is sold.
const std = @import("std");
const model = @import("../catalog/model.zig");
const specs = @import("../catalog/types/economy.zig");
const World = @import("../sim/world.zig").World;
const Match = @import("../sim/match.zig").Match;
const max_entities = model.max_entities;
pub const Bank = specs.Bank;
pub const Farm = specs.Farm;
pub const Account = specs.Account;
pub const Crates = specs.Crates;
pub const Balance = specs.Balance;
pub const Loan = specs.Loan;
pub const Collector = specs.Collector;
pub const Pickup = specs.Pickup;

// Farm weapons have their own cadence and cash model in PCAT. Bind their
// common projectile once so collisions, hit inheritance and Factory.Flush
// use the same actors and ordering as combat projectiles.
const production = model.Attack{
    .weapon_name = "WeaponModel_Weapon",
    .projectile_name = "ProjectileModel_Projectile",
    .radius = 5,
    .pierce = 9999999,
    .persist = 9999999,
    .ignore_blockers = true,
    .step = 0,
    .lifetime = 1,
    .damage = 0,
    .period = 3,
    .reach = 0,
    .camo = false,
    // Projectile.IsCollisionValid (fb2dc0): no FilterInvisible on crates.
    .sees_camo = true,
};

fn productionAttack(m: *Match) !u32 {
    const bank = &m.bank;
    const base = m.data().setup.attacks.len;
    // Normal derived attacks always have a base ID.
    for (bank.keys.items, 0..) |entry, i| if (entry.base == model.none) return @intCast(base + i);
    const alloc = m.storage.allocator();
    const id: u32 = @intCast(base + bank.values.items.len);
    try bank.keys.ensureUnusedCapacity(alloc, 1);
    try bank.values.append(alloc, production);
    bank.keys.appendAssumeCapacity(.{ .base = model.none, .change = .{}, .effects = &.{} });
    return id;
}

pub fn bind(m: *Match, alloc: std.mem.Allocator, slots: *std.ArrayList(model.Weapon), input: *const Input) ![]const Economy.Production {
    var count: usize = 0;
    for (input.accounts) |a| count += @intFromBool(a.farm != null);
    if (count == 0) return &.{};
    const attack = try productionAttack(m);
    const result = try alloc.alloc(Economy.Production, count);
    var next: usize = 0;
    for (input.accounts, 0..) |a, index| {
        const farm = input.farms[a.farm orelse continue];
        const entry = &result[next];
        next += 1;
        entry.account = index;
        const t = m.tower(a.owner) orelse return error.InvalidAccount;
        entry.bonus = if (farm.bank != null) try @import("../towers/support.zig").bankBonus(m, t) else 0;
        // Rebinding may already have carried a slot for a surviving crate.
        for (slots.items, 0..) |w, i| {
            if (w.owner == a.owner and w.attack == attack) {
                entry.slot = @intCast(i);
                break;
            }
        } else {
            entry.slot = @intCast(slots.items.len);
            try slots.append(alloc, .{ .owner = a.owner, .attack = attack, .pos = a.pos, .mode = .First, .income = 1, .ready = 0 });
        }
    }
    return result;
}

fn fraction(p: *const Pickup) f32 {
    return if (p.duration > 0) @min(1, @as(f32, @floatFromInt(p.age)) * (1.0 / 60.0) / p.duration) else 1;
}

// PCAT 117 carries the horizontal curve only. BananaFarm's shared
// HeightOffsetProjectileModel.samples (build 27219645, array 67811).
const heights = [_]f32{
    0,         4.1982737, 8.12504,   11.789365, 15.200316, 18.366962, 21.298367, 24.0036,   26.49173,  28.771816,
    30.852936, 32.744152, 34.45453,  35.993137, 37.369045, 38.591316, 39.66902,  40.611217, 41.426983, 42.12538,
    42.715485, 43.20635,  43.607056, 43.926655, 44.174225, 44.358837, 44.489548, 44.575424, 44.62554,  44.64897,
};

// ArriveAtTarget.Process (face00) interpolates Z with the travel curve.
// HeightOffsetProjectile.Process (fe6af0) samples the raw time fraction.
fn pickupHeight(p: *const Pickup, input: *const Input) f32 {
    if (p.trap != null or p.drop != null or p.age == 0 or p.seeking != 0) return p.start_z;
    const arrival = input.farms[p.farm].arrival orelse return p.start_z;
    const t = fraction(p);
    const z = p.start_z + (p.end_z - p.start_z) * arrival.progress(t);
    return z + @import("../catalog/types/flight.zig").Arrival.interpolate(if (arrival.heights.len != 0) arrival.heights else &heights, t);
}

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
        // Markets have a zero-lifespan Age and no Pickup. Cash.Exhausted
        // (fbec90) pays salvage on the first process after launch.
        if (farm.arrival == null) return p.value * farm.salvage;
        break :blk @import("../towers/trap.zig").Collection{ .delay = farm.delay, .duration = farm.duration, .collect = farm.collect, .salvage = farm.salvage };
    };
    p.age += 1;
    if (p.seeking != 0 and p.age == 1 and p.target == null) return null;
    if (p.target == null) {
        const t = fraction(p);
        if (p.seeking == 0 and p.drop == null and p.trap == null) p.pos = p.start.add(p.end.sub(p.start).scaled(input.farms[p.farm].arrival.?.progress(t)));
        if (p.seeking == 0 and p.trap != null and p.duration > 0) p.pos = p.start.add(p.end.sub(p.start).scaled(t));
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
                if (p.seeking == 0) p.start_z = pickupHeight(p, input);
                p.start_z += (0 - p.start_z) * collector.rules.lerp;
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

pub fn collect(self: *Economy, world: *World, phase: enum { idle, early, farm }) void {
    var count: usize = 0;
    for (self.pickups.items) |*p| {
        const live = p.projectile != null and p.trap == null and p.drop == null;
        if (live != (phase == .farm)) {
            self.pickups.items[count] = p.*;
            count += 1;
            continue;
        }
        if (p.drop) |*delivery| {
            if (delivery.wait != 0) {
                // A live transport releases the pickup on its own turn.
                // Legacy schedules have no projectile and use a countdown.
                if (p.projectile == null) {
                    delivery.wait -= 1;
                    if (delivery.wait == 0) world.next_shot += 1;
                }
                self.pickups.items[count] = p.*;
                count += 1;
                continue;
            }
        } else if (phase == .idle) {
            self.pickups.items[count] = p.*;
            count += 1;
            continue;
        }
        const paid = advancePickup(p, &world.data.economy);
        if (live) {
            const index = world.process_list.shots.get(p.projectile.?.id) orelse continue;
            const shot = &world.shots.items[index];
            if (paid != null) {
                shot.ttl = 1;
                p.projectile = null;
            } else {
                shot.pos = p.pos;
                shot.height = pickupHeight(p, &world.data.economy);
            }
        } else if (p.drop != null) if (p.projectile) |link| {
            if (world.process_list.shots.get(link.id)) |index| {
                const shot = &world.shots.items[index];
                shot.pos = p.pos;
                if (paid != null) shot.pierce = 0;
            }
        };
        if (paid) |payment| {
            // Full pickups expire on their own process turn, after the
            // weapon has counted them in FilterEmission (fa15f0).
            // Collection runs earlier here, so retain that final delay.
            if (p.projectile != null and p.drop == null) {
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

// Accounts follow placement order. Run each production weapon between
// its combat neighbours so shared RNG and ordered fires agree on ties.
pub fn produceBefore(world: *World, cursor: *usize, owner: ?i64) !void {
    const self = &world.economy;
    const input = &world.data.economy;
    while (cursor.* < self.production.len) : (cursor.* += 1) {
        const source = self.production[cursor.*];
        const a = input.accounts[source.account];
        if (owner) |id| if (a.owner >= id) break;
        const b = &self.balances[source.account];
        const index = a.farm.?;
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
        // EmissionsPerRoundFilter.Process (f9ad80) queues after Weapon.Process
        // (f41f80). The next weapon turn can consume the queued emission.
        if (b.next >= farm.count or world.tick < b.ready or world.tick <= farm.due(input.first, input.duration, b.next)) continue;
        const pos = if (farm.bank != null) a.pos else Farm.randomPosition(farm.radius, farm.border, a.pos, &world.rng) orelse continue;
        const attack = world.data.weapons[source.slot].attack;
        try world.fires.append(world.alloc, .{ .owner = a.owner, .attack = attack, .rate = farm.interval, .offset = 0, .last = world.tick });
        b.next += 1;
        b.ready = world.tick + farm.interval;
        // BananaCentralBuff.Mutate (1012e70) changes both endpoints before
        // Cash.RollAmount. SendToBank.Emit (f3d6d0) uses maximum directly.
        farm.bonus += source.bonus;
        farm.low *= a.central;
        farm.high *= a.central;
        if (farm.bank != null) farm.high *= input.multiplier;
        const value = farm.amount(&world.rng) * a.income;
        if (farm.bank) |bank| {
            b.cash = @min(bank.capacity, b.cash + value);
            b.interest_from += value;
        } else {
            if (self.pickups.items.len >= max_entities) return error.TooManyPickups;
            const start = a.pos.add(.{ .y = -farm.eject / @import("../core/track.zig").camera });
            const start_z = a.z + farm.eject;
            try world.addShot(.{
                .id = world.next_shot,
                .weapon = source.slot,
                .attack = attack,
                .pos = start,
                .origin = start,
                .dir = .{},
                .height = start_z,
                .ttl = @max(1, farm.duration),
                .pierce = production.pierce,
                .radius = production.radius,
                .step = 0,
                .straight = true,
            });
            if (a.regrow > 0) b.regrows += 1;
            const peel = a.regrow > 0 and b.regrows >= a.regrow;
            if (peel) b.regrows -= a.regrow;
            try self.pickups.append(world.alloc, .{
                .projectile = .{ .id = world.next_shot, .model = .{ .name = production.projectile_name, .pierce = production.pierce } },
                .regrow = if (peel) a.peel_duration else 0,
                .owner = a.owner,
                .farm = index,
                .value = value,
                .start = start,
                .pos = start,
                .end = pos,
                .start_z = start_z,
                .end_z = 0,
                .duration = if (farm.arrival) |arrival| arrival.duration(pos.sub(start), -start_z) else 0,
            });
            for (input.collectors) |collector| {
                if (farm.arrival == null or collector.owner <= a.owner or collector.camo_only or collector.rules.wait != 0) continue;
                const diff = collector.center.sub(start);
                if (@sqrt(diff.len2()) >= collector.radius) continue;
                const p = &self.pickups.items[self.pickups.items.len - 1];
                p.pos = p.pos.add(diff.scaled(collector.rules.lerp));
                p.start_z += (0 - p.start_z) * collector.rules.lerp;
                p.seeking = 1;
                const shot = &world.shots.items[world.shots.items.len - 1];
                shot.pos = p.pos;
                shot.height = p.start_z;
                break;
            }
            world.next_shot += 1;
        }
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

const test_farm = Farm{
    .count = 8,
    .interval = 3,
    .radius = .{ 20, 40 },
    .border = 7,
    .low = 32.5,
    .high = 32.5,
    .bonus = 0.3,
    .salvage = 0,
    .eject = 23.2,
};

fn testWorld(alloc: std.mem.Allocator, farm: Farm, central: f32) !World {
    return World.initPrepared(alloc, .{
        .tick = 0,
        .lives = 1,
        .shield = 0,
        .cash = 0,
        .next_bloon = 1,
        .next_shot = 1,
        .paths = &.{.{ .length = 100, .spawn = 0, .leak = 100, .segments = &.{.{ 0, 0, 1, 0, 100 }} }},
        .layers = &.{.{ .hp = 1, .step = 1, .speed = 1, .radius = 6, .danger = 1, .cash = 1, .leak = 1, .properties = 0, .camo = true, .moab = false, .distribute = true, .grow_frames = 180 }},
        .schedule = &.{.{ .frame = 60, .layer = 0, .path = 0, .hp = 1 }},
        .attacks = &.{production},
        .weapons = &.{.{ .owner = 1, .attack = 0, .pos = .{}, .mode = .First, .income = 1, .ready = 0 }},
        .firing = 0,
        .shots = &.{},
        .economy = .{
            .first = 1,
            .duration = 30,
            .accounts = try alloc.dupe(Account, &.{.{ .owner = 1, .pos = .{}, .z = 0, .farm = 0, .income = 1, .central = central, .round_cash = 0, .round_lives = 0 }}),
            .balances = &.{.{ .next = 0, .ready = 0, .cash = 0, .interest_from = 0 }},
            .banks = if (farm.bank != null) &.{0} else &.{},
            .farms = try alloc.dupe(Farm, &.{farm}),
        },
    }, &.{.{ .count = 0, .height_count = 0, .heights = null, .points = &.{} }});
}

test "bank fires after the filter, draws no targets and adds Bank Hack before interest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var farm = test_farm;
    farm.bank = .{ .capacity = 7000, .interest = 0.15, .auto = false };
    var w = try testWorld(arena.allocator(), farm, 1);
    w.economy.production = &.{.{ .account = 0, .slot = 0, .bonus = 0.12 }};
    for ([_]u32{ 2, 6, 10, 14, 19, 23, 27, 32 }) |due| {
        while (w.tick < due) {
            try @import("../sim/round.zig").advance(&w);
            try std.testing.expectEqual(@as(usize, @intFromBool(w.tick == due)), w.fires.items.len);
        }
        try std.testing.expectEqual(due, w.fires.items[0].last);
    }
    try std.testing.expectEqual(0, w.rng.draws);
    try std.testing.expectEqual(0, w.shots.items.len);
    finish(&w.economy, &w);
    try std.testing.expectEqual(@as(f32, 424.58), w.economy.balances[0].cash);
}

test "market fires a zero-lifespan projectile and pays once on its next turn" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var farm = test_farm;
    farm.count = 16;
    farm.low = 70;
    farm.high = 70;
    farm.salvage = 1;
    var w = try testWorld(arena.allocator(), farm, 1);
    w.economy.production = &.{.{ .account = 0, .slot = 0, .bonus = 0 }};
    const advance = @import("../sim/round.zig").advance;
    try advance(&w);
    try std.testing.expectEqual(0, w.rng.draws);
    try advance(&w);
    try std.testing.expectEqual(2, w.rng.draws);
    try std.testing.expectEqual(1, w.shots.items.len);
    try std.testing.expectEqual(@as(f32, 23.2), w.shots.items[0].height);
    try std.testing.expectEqual(0, w.cash);
    try advance(&w);
    try std.testing.expectEqual(0, w.shots.items.len);
    try std.testing.expectEqual(91, w.cash);
    try advance(&w);
    try std.testing.expectEqual(91, w.cash);
    try std.testing.expectEqual(0, w.fires.items.len);
    try advance(&w);
    try std.testing.expectEqual(5, w.fires.items[0].last);
}

test "Banana Central boosts a collidable crate until collection" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var farm = test_farm;
    farm.low = 300;
    farm.high = 300;
    farm.duration = 1800;
    farm.collect = 10;
    farm.delay = 2;
    farm.arrival = .{ .time = 1.0 / 60.0, .speed = 0, .samples = &.{ 0, 1 }, .collide = true, .expire = false, .rotate = false, .follow = false };
    var w = try testWorld(arena.allocator(), farm, 1.25);
    w.economy.production = &.{.{ .account = 0, .slot = 0, .bonus = 0 }};
    const advance = @import("../sim/round.zig").advance;
    try advance(&w);
    try advance(&w);
    w.data.economy.cursor = w.economy.pickups.items[0].end;
    try advance(&w);
    const shot = &w.shots.items[0];
    try std.testing.expectEqual(w.data.economy.cursor.?, shot.pos);
    try std.testing.expectEqual(@as(f32, 44.64897), shot.height);
    try w.addBloon(.{ .id = 1, .path = 0, .layer = 0, .hp = 1, .pos = shot.pos, .distance = 20 });
    try w.collisions.beginFill(w.alloc, 1);
    w.collisions.addSlot(0, 0, shot.pos, w.data.layers[0].radius);
    try @import("../combat/projectile.zig").checkCollisions(shot, &w);
    try std.testing.expectEqual(9999998, shot.pierce);
    try std.testing.expectEqual(1, w.bloons.items[0].hp);
    try advance(&w);
    try std.testing.expectEqual(0, w.shots.items.len);
    try std.testing.expectEqual(@as(f32, 375) * @as(f32, 1.3), w.cash);
}
