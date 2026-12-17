//! Banana Farmer Pro. The cash and ammunition loops live in Economy so
//! timers, rebinds and forks see the same pickups and loan balances.
const std = @import("std");
const sim = @import("../sim/match.zig");
const money = @import("economy.zig");
const Match = sim.Match;
const Tower = sim.Tower;
const World = @import("../sim/world.zig").World;
const inRange = @import("../towers/support.zig").within;
const Banker = money.Collector.Banker;

fn farm(m: *const Match, t: *const Tower) bool {
    return std.mem.eql(u8, m.data().shop[t.shop].name, "BananaFarm");
}

pub fn links(m: *const Match, t: *const Tower) bool {
    const f = m.profile(t).farmer orelse return false;
    return f.regrow != 0;
}

pub fn canLink(m: *const Match, t: *const Tower, id: i64) bool {
    if (!links(m, t) or id == t.farm_link or t.lifted or @import("../maps/maps.zig").blocked(m, t)) return false;
    if (id == -1) return true;
    const other = m.tower(id) orelse return false;
    return farm(m, other) and !other.lifted and !@import("../maps/maps.zig").blocked(m, other);
}

pub fn link(m: *Match, t: *Tower, id: i64) !void {
    if (!canLink(m, t, id)) return error.InvalidFarmLink;
    t.farm_link = id;
    m.dirty = true;
}

fn amongFirst(m: *const Match, farmer: *const Tower, target: *const Tower, count: u32) bool {
    var before: u32 = 0;
    for (m.towers.items) |*other| {
        if (other.id == target.id) break;
        if (farm(m, other) and !other.passenger and inRange(farmer.pos, other.pos, farmer.range)) before += 1;
    }
    return before < count;
}

// CamoBananas.TowerFilter (100fe00), RegrowBananas.TowerEnter (1011c40),
// MonkeyBanker.OnTowerEnter (106cd60) and the mutators 155acf0/156d170.
pub fn configure(m: *const Match, target: *const Tower, account: *money.Account) void {
    if (!farm(m, target)) return;
    const index = account.farm orelse return;
    const bank = m.data().setup.economy.farms[index].bank != null;
    var n: u32 = 0;
    for (m.towers.items) |*source| {
        const f = m.profile(source).farmer orelse continue;
        if (source.passenger or source.lifted) continue;
        const inside = inRange(source.pos, target.pos, source.range);
        if (f.regrow != 0 and (source.farm_link == target.id or (inside and f.bureau))) {
            // Strong uses one projectile per regrow, weak uses the model
            // count (BananaFarmerRegrowBananasModel..ctor, 15553a0).
            if (account.regrow != 1) {
                account.regrow = if (f.bureau and source.farm_link == target.id) 1 else f.regrow;
                account.peel_duration = f.peel_duration;
            }
        }
        if (!inside) continue;
        if (f.camo) |c| if (account.camo == null and amongFirst(m, source, target, c.farms)) {
            account.camo = c;
        };
        if (bank) if (f.bank) |b| {
            n += 1;
            if (account.banker == null or b.deposit > account.banker.?.deposit) account.banker = b;
        };
    }
    if (account.banker) |*b| {
        const count: f32 = @floatFromInt(@min(b.max, n));
        account.income *= 1 + b.base + b.step * count;
        b.increment = @min(b.increment * count, b.cap);
    }
}

fn amount(b: Banker, funds: f64) f32 {
    return if (b.deposit > 0) @min(b.deposit, @max(0, @as(f32, @floatCast(funds)))) + b.increment else 0;
}

fn borrow(a: std.mem.Allocator, loans: *[]money.Loan, id: i64, value: f32) !void {
    const next = try a.alloc(money.Loan, loans.len + 1);
    @memcpy(next[0..loans.len], loans.*);
    next[loans.len] = .{ .owner = id, .amount = value, .rate = 0.5, .collected = 0 };
    loans.* = next;
}

// MonkeyBanker.OnTowerUpgraded (106cee0) deposits on unlocking a bank.
// Deposit (106c250) caps principal against available cash, then applies
// the local stacking bonus. The loan recovers half of future income.
pub fn upgrade(m: *Match, t: *Tower) !void {
    const index = m.profile(t).farm orelse return;
    const bank = m.data().setup.economy.farms[index].bank orelse return;
    if (!farm(m, t)) return;
    var n: u32 = 0;
    var best: ?Banker = null;
    for (m.towers.items) |*source| {
        const f = m.profile(source).farmer orelse continue;
        const b = f.bank orelse continue;
        if (source.passenger or source.lifted) continue;
        if (b.deposit != 0) best = b;
        if (inRange(source.pos, t.pos, source.range)) n += 1;
    }
    var b = best orelse return;
    b.increment = @min(b.increment * @as(f32, @floatFromInt(@min(n, b.max))), b.cap);
    const value = @min(bank.capacity - t.bank, amount(b, m.cash));
    if (value <= 0) return;
    try borrow(m.storage.allocator(), &m.loans, t.id, value);
    t.bank += value;
    t.deposited += value;
}

pub fn collect(world: *World, account: money.Account, balance: *money.Balance, bank: money.Bank) !void {
    if (balance.cash < bank.capacity) return;
    const cfg = account.banker orelse return;
    const self = &world.economy;
    const gain = balance.cash - balance.deposited;
    balance.earned += gain;
    self.receive(world, balance.deposited);
    self.receive(world, gain);
    const value = @min(bank.capacity, amount(cfg, world.cash));
    if (value > 0) try borrow(world.alloc, &self.loans, account.owner, value);
    balance.cash = value;
    balance.deposited = value;
    balance.interest_from = 0;
}

pub fn ammo(world: *World, id: i64) ?*u32 {
    for (world.data.economy.accounts, world.economy.balances) |a, *b| {
        if (a.owner == id) return &b.peels;
    }
    return null;
}
