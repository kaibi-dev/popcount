//! Per-player GeraldoShopInventory. The compiled item definitions stay in
//! the catalog. Deployments and stock counters are independent on a fork.
const std = @import("std");
const sim = @import("../../sim/match.zig");
const Match = sim.Match;
const Tower = sim.Tower;
const graph = @import("../../catalog/catalog.zig");
const model = @import("../../catalog/model.zig");
const Vec = @import("../../core/track.zig").Vec;
const World = @import("../../sim/world.zig").World;
const place = @import("../../maps/placement.zig");
const spec = @import("../../powers/items.zig");
const Kind = spec.Kind;
const Buffs = @import("../../powers/consumables.zig").Buffs;
const Text = []const u8;
const none = model.none;
const eq = std.mem.eql;

const Stock = struct {
    count: u32 = 0,
    from: u32 = none,
    unlocked: u32 = none,
    purchases: u32 = 0,
};
pub const Deployment = struct {
    id: i64,
    owner: i64,
    key: u32,
    kind: Kind,
    version: *const spec.Version,
    pos: Vec,
    height: f32,
    worth: f32,
    damage: u64 = 0,
    pops: u64 = 0,
    remaining: u32,
    counter: u32 = 0,
    buffs: Buffs = .{},

    pub fn sale(self: *const Deployment, m: *const Match) f32 {
        const value = if (self.kind == .RareQuincyActionFigure) m.geraldo.price(m, self.kind) else self.worth;
        return @ceil(@min(10000000, value * @min(0.95, m.data().sell + self.version.sell)));
    }
};

pub const Store = struct {
    hero: i64 = -1,
    level: u32 = 0,
    stock: [spec.count]Stock = @splat(.{}),
    restocked: bool = false,
    from_xp: bool = false,
    rabbits: u32 = 0,
    units: std.ArrayList(Deployment) = .empty,

    pub fn find(self: *const Store, id: i64) ?*Deployment {
        for (self.units.items) |*u| if (u.id == id) return u;
        return null;
    }
    pub fn ground(self: *const Store, slot: u32) ?*Deployment {
        if (slot < 0x10000000) return null;
        for (self.units.items) |*u| {
            if ((slot & ~@as(u32, 63)) != u.key) continue;
            if (u.kind == .ShootyTurret or u.kind == .GenieBottle) return u;
        }
        return null;
    }
    fn placed(self: *const Store, name: Text) bool {
        if (name.len == 0) return false;
        for (self.units.items) |*u| if (eq(u8, name, u.version.tower)) return true;
        return false;
    }

    // CheckInitialReplenishFromRound (12bda80), OnTowerUpgraded (12bef40).
    pub fn open(self: *Store, m: *const Match, t: *const Tower, p: *const graph.Profile) void {
        const shop = &m.data().geraldo.?;
        self.hero = t.id;
        self.level = p.hero.?.level;
        const round = m.number - 1 + @as(u32, @intFromBool(self.from_xp));
        for (shop.items, &self.stock) |*item, *stock| {
            if (item.level > self.level or stock.from != none) continue;
            stock.* = .{ .count = item.initial, .from = round, .unlocked = round };
        }
        if (!p.restock or self.restocked) return;
        self.restocked = true;
        for (shop.items, &self.stock) |*item, *stock| {
            if (item.unique and self.placed(item.blocked)) continue;
            stock.count = item.max;
            stock.from = round;
        }
    }

    // IncreaseTowerWorthOverRoundsModel.GetWorthMultiplier (15732d0)
    // uses separate single-precision powers split at both tier boundaries.
    pub fn price(self: *const Store, m: *const Match, kind: Kind) f32 {
        const s = &m.data().geraldo.?;
        const i = @backingInt(kind);
        var amount: f32 = @floatFromInt(s.items[i].cost);
        if (kind == .RareQuincyActionFigure) {
            const from = self.stock[i].unlocked;
            const now = m.number - 1;
            const cuts = [4]u32{ 0, s.worth.brackets[0], s.worth.brackets[1], std.math.maxInt(u32) };
            var scale: f32 = 1;
            for (s.worth.rates, 0..) |rate, j| {
                const elapsed = @min(now, cuts[j + 1]) -| @max(from, cuts[j]);
                if (elapsed != 0) scale *= std.math.pow(f32, 1 + rate, @floatFromInt(elapsed));
            }
            amount *= scale;
        }
        return model.roundEven(@min(1.0e7, amount) / 5) * 5;
    }

    fn offer(self: *const Store, m: *const Match, q: *const spec.Item) bool {
        const stock = self.stock[@backingInt(q.name)];
        return self.hero != -1 and self.level >= q.level and stock.count != 0 and (q.limit == 0 or stock.purchases < q.limit) and
            (q.between or m.active) and q.allowed(m.data().mode) and !self.placed(q.blocked);
    }

    pub fn remove(self: *Store, id: i64) void {
        if (self.hero == id) {
            self.hero = -1;
            self.level = 0;
            self.rabbits = 0;
        }
        var i: usize = 0;
        while (i < self.units.items.len) {
            if (self.units.items[i].owner == id) {
                _ = self.units.orderedRemove(i);
            } else i += 1;
        }
    }

    pub fn sell(self: *Store, m: *Match, id: i64) !bool {
        for (self.units.items, 0..) |*u, i| {
            if (u.id != id) continue;
            if (!u.version.selectable or m.data().no_sell) return error.SellingDisabled;
            const amount = u.sale(m);
            try self.destroy(m, u);
            _ = self.units.orderedRemove(i);
            self.remove(id);
            m.receive(amount);
            m.refresh();
            return true;
        }
        return false;
    }

    fn destroy(self: *const Store, m: *Match, u: *const Deployment) !void {
        if (u.version.attack == none) return;
        try m.ensureBound();
        const w = &m.world.?;
        try release(w, self.hero, u.version.attack, u.pos, u.height, 0, false);
        try m.harvest(w);
    }

    // OnRoundEnd (12beae0). A full stack resets its clock, a purchase
    // doesn't. A unique item cannot regenerate until its tower is gone.
    pub fn finish(self: *Store, m: *Match, w: *World) !void {
        const shop = &m.data().geraldo.?;
        const round = m.number - 1;
        for (shop.items, &self.stock) |*item, *stock| {
            if (stock.from == none) continue;
            if (stock.count >= item.max) stock.from = round;
            if (round < stock.from +| item.rounds or (item.unique and self.placed(item.blocked))) continue;
            stock.count = @min(stock.count + item.add, item.max);
            stock.from = round;
        }
        var changed = false;
        for (m.towers.items) |*t| changed = t.items.finish() or changed;
        var i: usize = 0;
        while (i < self.units.items.len) {
            const u = &self.units.items[i];
            changed = u.buffs.finish() or changed;
            if (u.remaining != 0) {
                u.remaining -= 1;
                if (u.remaining == 0) {
                    if (u.version.attack != none) {
                        try release(w, self.hero, u.version.attack, u.pos, u.height, 0, false);
                        m.next_shot = w.next_shot;
                        m.rng = w.rng;
                    }
                    const id = u.id;
                    _ = self.units.orderedRemove(i);
                    self.remove(id);
                    changed = true;
                    continue;
                }
            }
            i += 1;
        }
        if (changed) m.refresh();
    }

    fn deploy(self: *Store, m: *Match, kind: Kind, version: *const spec.Version, owner: i64, pos: Vec, height: f32, worth: f32) !void {
        if (self.units.items.len >= graph.max_towers) return error.TooManyItems;
        const id = nextId(m);
        const key = m.abilities.next_child;
        try self.units.append(m.storage.allocator(), .{
            .id = id,
            .owner = owner,
            .key = key,
            .kind = kind,
            .version = version,
            .pos = pos,
            .height = height,
            .worth = worth,
            .remaining = version.rounds,
        });
        m.abilities.next_child +%= 64;
        if (m.abilities.next_child >= 0x80000000) m.abilities.next_child = 0x10000000;
        m.next_id = id + 1;
    }

    // Planning and execution consume the same quote. Eligibility checks
    // work on a copy of the recipient's timed buffs and never consume stock.
    pub const Purchase = struct {
        cost: f32,
        target: i64 = -1,
        effect: union(enum) {
            heal,
            launch: f32,
            deploy: struct { owner: i64, pos: Vec, height: f32 },
            rabbit: f32,
            cape: u32,
            buff: Buffs,
        },
    };

    fn attach(self: *const Store, m: *const Match, kind: Kind, pos: Vec, cost: f32) !Purchase {
        const chosen = selection(m, pos) orelse return error.InvalidItemTarget;
        const d = m.data();
        const shop = &d.geraldo.?;
        const parent = m.tower(chosen);
        if (parent) |t| if (t.paragon != null) return error.InvalidItemTarget;
        if (kind == .BottleHotSauce) {
            if (self.units.items.len >= graph.max_towers) return error.TooManyItems;
            for (self.units.items) |*unit| if (unit.kind == .BottleHotSauce and unit.owner == chosen) return error.ItemAlreadyActive;
            const child = if (parent == null) self.find(chosen) orelse return error.InvalidItemTarget else null;
            if (child) |u| if (u.kind == .GenieBottle) return error.InvalidItemTarget;
            return .{ .cost = cost, .target = chosen, .effect = .{ .deploy = .{
                .owner = chosen,
                .pos = if (parent) |t| t.pos else child.?.pos,
                .height = if (parent) |t| t.terrain.height else child.?.height,
            } } };
        }
        var buffs: Buffs = undefined;
        if (parent) |t| {
            if (kind == .WornHerosCape) return .{ .cost = cost, .target = chosen, .effect = .{ .cape = try replacement(d, t) } };
            if (kind == .Fertilizer) {
                if (!eq(u8, d.shop[t.shop].name, "BananaFarm")) return error.InvalidItemTarget;
                const q = shop.fertilizer;
                for (t.tiers, [_]i32{ q.path1TierLimit, q.path2TierLimit, q.path3TierLimit }) |tier, max| if (max > 0 and tier > max) return error.InvalidItemTarget;
            }
            buffs = t.items;
            try buffs.give(d, m.profile(t).weapons, kind, self.level);
        } else {
            const unit = self.find(chosen) orelse return error.InvalidItemTarget;
            if (kind == .WornHerosCape or kind == .Fertilizer) return error.InvalidItemTarget;
            const attack = unit.version.unit orelse return error.InvalidItemTarget;
            buffs = unit.buffs;
            try buffs.give(d, attack.weapons, kind, self.level);
        }
        return .{ .cost = cost, .target = chosen, .effect = .{ .buff = buffs } };
    }

    pub fn quote(self: *const Store, m: *const Match, index: u32, pos: Vec) !Purchase {
        const shop = if (m.data().geraldo) |*s| s else return error.ShopUnavailable;
        if (index >= shop.items.len) return error.UnknownItem;
        const q = &shop.items[index];
        const hero = m.tower(self.hero) orelse return error.ShopUnavailable;
        if (!self.offer(m, q) or hero.lifted) return error.ItemUnavailable;
        const cost = self.price(m, q.name);
        if (cost > m.cash) return error.InsufficientCash;
        switch (q.name) {
            .RejuvPotion => return .{ .cost = cost, .effect = .heal },
            .StackOfOldNails, .TubeOfAmazoGlue, .BladeTrap => {
                var spots = @import("../supply.zig").Segments{ .paths = if (m.world) |*w| w.data.paths else m.data().setup.paths, .caches = m.catalog.caches, .origin = pos, .reach = 5 };
                const spot = spots.next() orelse return error.InvalidPlacement;
                return .{ .cost = cost, .effect = .{ .launch = spot.height } };
            },
            .ShootyTurret, .CreepyIdol, .RareQuincyActionFigure, .GenieBottle, .ParagonPowerTotem => {
                if (self.units.items.len >= graph.max_towers) return error.TooManyItems;
                const loc = location(m, pos, q.version(self.level).?.radius) orelse return error.InvalidPlacement;
                return .{ .cost = cost, .effect = .{ .deploy = .{ .owner = self.hero, .pos = pos, .height = loc.height } } };
            },
            .PetRabbit => {
                if (self.rabbits + 1 >= shop.rabbits and self.units.items.len >= graph.max_towers) return error.TooManyItems;
                const loc = location(m, pos, shop.rabbitRadius) orelse return error.InvalidPlacement;
                if (pos.sub(hero.pos).len2() > hero.range * hero.range) return error.InvalidPlacement;
                return .{ .cost = cost, .effect = .{ .rabbit = loc.height } };
            },
            else => return self.attach(m, q.name, pos, cost),
        }
    }

    pub fn buy(self: *Store, m: *Match, index: u32, pos: Vec) !void {
        try self.purchase(m, index, pos, true);
    }

    // GeraldoPurchaseManager.Activate (12741a0) debits the purchase and
    // dispatches behaviors. GeraldoItem.Activate (516ff0) is empty. The
    // bridge's PurchaseGeraldoItem alone omits the separate tower placement.
    pub fn purchase(self: *Store, m: *Match, index: u32, pos: Vec, place_tower: bool) !void {
        const sale = try self.quote(m, index, pos);
        const shop = &m.data().geraldo.?;
        const q = &shop.items[index];
        const v = q.version(self.level);
        switch (sale.effect) {
            .heal => {
                if (m.lives < m.data().setup.lives) m.lives = @min(m.lives + shop.heal, m.data().setup.lives);
                for (m.abilities.slots.items) |*slot| slot.timer.remaining = 0;
            },
            .launch => |z| {
                try m.ensureBound();
                const w = &m.world.?;
                const direction: f32 = if (q.rotate) @floatFromInt(w.rng.between(0, 360)) else 0;
                try release(w, self.hero, v.?.attack, pos, z, direction, q.name == .BladeTrap and m.tower(self.hero).?.camo);
                try m.harvest(w);
            },
            .deploy => |u| if (deploys(q.name, place_tower)) try self.deploy(m, q.name, v.?, u.owner, u.pos, u.height, sale.cost),
            .rabbit => |z| {
                if (self.rabbits + 1 >= shop.rabbits) {
                    try self.deploy(m, q.name, v.?, self.hero, pos, z, sale.cost);
                    self.rabbits = 0;
                } else {
                    self.rabbits += 1;
                    m.next_id = nextId(m) + 1;
                }
            },
            .cape => |shop_id| try transform(m, m.tower(sale.target).?, sale.cost, shop_id),
            .buff => |buffs| {
                if (m.tower(sale.target)) |t| t.items = buffs else self.find(sale.target).?.buffs = buffs;
            },
        }
        m.cash -= sale.cost;
        self.stock[index].count -= 1;
        self.stock[index].purchases += 1;
        m.refresh();
    }

    pub fn observe(self: *const Store, m: *const Match, a: std.mem.Allocator) !?Observation {
        const shop = if (m.data().geraldo) |*s| s else return null;
        const items = try a.alloc(Entry, shop.items.len);
        for (shop.items, &self.stock, items) |*q, stock, *row| {
            const cost = self.price(m, q.name);
            row.* = .{ .item = q.name, .cost = cost, .level = q.level, .stock = stock.count, .max = q.max, .purchases = stock.purchases, .available = self.offer(m, q) and cost <= m.cash, .replenishRound = if (stock.from == none or stock.count >= q.max) null else stock.from +| q.rounds +| 1 };
        }
        const units = try a.alloc(Unit, self.units.items.len);
        for (self.units.items, units) |*u, *row| row.* = .{
            .id = u.id,
            .owner = u.owner,
            .name = u.version.tower,
            .item = u.kind,
            .x = u.pos.x,
            .y = u.pos.y,
            .rounds = u.remaining,
            .sell = if (u.version.selectable and !m.data().no_sell) u.sale(m) else null,
            .power = u.version.power,
            .buffs = u.buffs,
        };
        return .{ .hero = self.hero, .level = self.level, .items = items, .units = units, .rabbits = self.rabbits };
    }
};
const Entry = struct { item: Kind, cost: f32, level: u32, stock: u32, max: u32, purchases: u32, available: bool, replenishRound: ?u32 };
const Unit = struct { id: i64, owner: i64, name: Text, item: Kind, x: f32, y: f32, rounds: u32, sell: ?f32, power: f32, buffs: Buffs };
const Observation = struct { hero: i64, level: u32, items: []const Entry, units: []const Unit, rabbits: u32 };

fn nextId(m: *const Match) i64 {
    var id = m.next_id;
    while (m.tower(id) != null or m.geraldo.find(id) != null) id += 1;
    return id;
}

fn selection(m: *const Match, pos: Vec) ?i64 {
    var id: ?i64 = null;
    var best: f32 = 20 * 20;
    for (m.towers.items) |*t| {
        const d = t.pos.sub(pos).len2();
        if (t.lifted or d > best) continue;
        best = d;
        id = t.id;
    }
    for (m.geraldo.units.items) |*u| {
        const d = u.pos.sub(pos).len2();
        if (!u.version.selectable or d > best) continue;
        best = d;
        id = u.id;
    }
    return id;
}

fn location(m: *const Match, pos: Vec, radius: f32) ?place.Location {
    const shape = place.Shape{ .radius = radius };
    if (@import("../subtower.zig").occupied(m, shape, pos) or @import("../air/redeploy.zig").reserved(m, shape, pos, -1)) return null;
    for (m.towers.items) |t| if (!t.lifted and shape.overlaps(pos, m.data().shop[t.shop].shape, t.pos)) return null;
    return place.location(m.data().setup.terrain.areas, m.data().geraldo.?.surfaces, 0, shape, &.{}, pos, .{ .ice = @import("../support.zig").frozen(m, pos) });
}

fn release(w: *World, owner: i64, attack: u32, pos: Vec, z: f32, direction: f32, camo: bool) !void {
    for (w.data.weapons[0..w.data.firing], 0..) |*part, i| {
        if (part.owner != owner or part.slot != 0) continue;
        const first = w.created.items.len;
        const shot = @import("../../combat/projectile.zig").Emission{ .weapon = @intCast(i), .attack = attack, .pos = pos, .height = z, .direction = direction };
        try shot.release(w);
        for (w.created.items[first..]) |*p| p.inherit_camo = camo;
        return w.flush();
    }
    return error.ShopUnavailable;
}

fn replacement(d: *const graph.Definition, t: *const Tower) !u32 {
    const cape = &d.geraldo.?.cape;
    if (!eq(u8, d.shop[t.shop].name, cape.base)) return error.InvalidItemTarget;
    for (t.tiers, cape.tiers) |n, limit| if (n > limit) return error.InvalidItemTarget;
    for (d.shop, 0..) |*s, i| if (eq(u8, s.name, cape.change)) return @intCast(i);
    return error.InvalidItemTarget;
}

// GeraldoChangeTowerBehavior.Activate (12e17e0) creates a fresh tower ID
// and carries the original value, damage, earnings and target type across.
fn transform(m: *Match, t: *Tower, cost: f32, i: u32) !void {
    const s = &m.data().shop[i];
    const id = nextId(m);
    var converted = Tower{ .shop = @intCast(i), .profile = s.base, .id = id, .pos = t.pos, .terrain = t.terrain, .worth = t.worth + cost, .damage = t.damage, .earned = t.earned, .pops = t.pops, .mode = t.mode, .ready = m.tick, .sellable = t.sellable, .cape = true, .items = t.items };
    try m.configure(&converted, s.base, true);
    m.abilities.remove(t.id);
    for (m.geraldo.units.items) |*child| if (child.owner == t.id) {
        child.owner = id;
    };
    if (m.stock[t.shop].remaining) |*n| n.* += 1;
    if (m.stock[i].remaining) |*n| n.* -|= 1;
    t.* = converted;
    m.next_id = id + 1;
    try m.abilities.bind(m, t, &.{});
}

fn deploys(kind: Kind, place_tower: bool) bool {
    // BottleHotSauce.Activate (12d1e00) installs its own attached child.
    return place_tower or kind == .BottleHotSauce;
}

test "the purchase bridge dispatches hot sauce and leaves placement separate" {
    for ([_]Kind{ .ShootyTurret, .CreepyIdol, .GenieBottle }) |kind| {
        try std.testing.expect(!deploys(kind, false));
        try std.testing.expect(deploys(kind, true));
    }
    try std.testing.expect(deploys(.BottleHotSauce, false));
}
