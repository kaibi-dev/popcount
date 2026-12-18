//! Tactical choices complement the fixed round-level build prefix.
//! The policy sees slots. The matching action table alone contains game IDs.
const std = @import("std");
const sim = @import("../sim/match.zig");
const Match = sim.Match;
const Tower = sim.Tower;
const Action = sim.Action;
const Slot = @import("../towers/abilities/casting.zig").Slot;
const Vec = @import("../core/track.zig").Vec;
const Samples = @import("../maps/grid.zig").Samples;
const base = @import("decisions.zig");
const num = base.num;
const none = @import("../catalog/model.zig").none;
const controller = @import("command.zig").controller;
const Allocator = std.mem.Allocator;

pub const Config = struct {
    anchors: []const Vec = &.{},
    investments: []const u32 = &.{},
    controllerOnly: bool = false,

    pub const max_investments = 16;
    pub fn validate(config: Config) !void {
        if (config.anchors.len > Samples.max_anchors or config.investments.len > max_investments) return error.TooManyCandidates;
        for (config.anchors, 0..) |p, i| {
            if (!std.math.isFinite(p.x) or !std.math.isFinite(p.y) or @abs(p.x) > 220 or @abs(p.y) > 160) return error.InvalidPoint;
            for (config.anchors[0..i]) |q| if (q.x == p.x and q.y == p.y) return error.DuplicatePoint;
        }
        for (config.investments, 0..) |v, i| {
            if (v == 0 or v == none or std.mem.findScalar(u32, config.investments[0..i], v) != null) return error.InvalidInvestment;
        }
    }
};

/// Only the tactical tail needs additional arguments. Targets are tower
/// slots, and unit is a deployed-item slot for sale or attachment.
pub const Arguments = extern struct {
    ability: f32 = -1,
    target: f32 = -1,
    unit: f32 = -1,
    points: f32 = 0,
    x2: f32 = 0,
    y2: f32 = 0,
    controller: f32 = 1,
    degree: f32 = -1,
    object: f32 = -1,
};

pub fn towerSlot(m: *const Match, id: i64) ?usize {
    for (m.towers.items, 0..) |*t, i| if (t.id == id) return i;
    return null;
}

fn samplesFor(m: *const Match, anchors: []const Vec) Samples {
    var focus: [2]?Vec = .{ null, null };
    if (m.world) |*w| {
        var close: f32 = std.math.inf(f32);
        var danger: f32 = -1;
        for (w.bloons.items) |*b| {
            if (b.hp == 0 or b.invulnerable) continue;
            const remaining = w.data.paths[b.path].remaining(b.distance);
            const rank = w.data.layers[b.layer].danger;
            if (remaining < close) {
                close = remaining;
                focus[0] = b.pos;
            }
            if (rank > danger) {
                danger = rank;
                focus[1] = b.pos;
            }
        }
    }
    return Samples.prepareSamples(m.data().setup.paths, m.catalog.caches, m.catalog.grid, anchors, focus);
}

const Source = struct {
    object: ?*const @import("../maps/maps.zig").Offer = null,
    slot: ?usize = null,
    cost: f32 = 0,
    coverage: f32 = 0,
    args: Arguments = .{},
};

pub const List = struct {
    a: Allocator,
    m: *Match,
    config: Config,
    samples: Samples,
    choices: std.ArrayList(base.Candidate) = .empty,
    args: std.ArrayList(Arguments) = .empty,
    preview: ?*Match = null,

    pub fn build(m: *Match, config: Config, a: Allocator) !struct { choices: []const base.Candidate, args: []Arguments } {
        if (m.phase != .playing or m.number - m.data().start >= m.data().rounds.len)
            return .{ .choices = &.{}, .args = &.{} };
        var list = List{ .a = a, .m = m, .config = config, .samples = samplesFor(m, config.anchors) };
        defer if (list.preview) |branch| branch.destroy();
        try list.gather();
        return .{ .choices = list.choices.items, .args = list.args.items };
    }

    // A new Scrapper or graveyard may still need bound launcher state.
    // Materialize that state once in a private branch. Merely reading a
    // view must never consume a random draw or change the real match.
    fn bound(list: *List) !*Match {
        if (list.m.world != null and !list.m.dirty) return list.m;
        if (list.preview == null) {
            list.preview = try list.m.fork();
            try list.preview.?.ensureBound();
        }
        return list.preview.?;
    }

    fn add(list: *List, q: Action, source: Source) !void {
        if (list.choices.items.len >= 262144) return error.TooManyCandidates;
        const op: sim.Op = @fromBackingInt(q.op);
        var args = source.args;
        // The bridge binds individual map objects. A supported opcode
        // alone cannot make a scene click executable in the companion.
        args.controller = num(controller(op) and (source.object == null or !source.object.?.offline_only));
        if (list.config.controllerOnly and args.controller == 0) return;
        const pos = if (source.object) |o| o.pos else q.pos;
        args.points = num(q.points);
        args.x2 = q.second.x;
        args.y2 = q.second.y;
        const t = if (source.slot) |i| &list.m.towers.items[i] else null;
        try list.choices.append(list.a, .{
            .action = q,
            .choice = .{
                .op = num(op),
                .shop = if (t) |tower| num(tower.shop) else if (q.shop != none) num(q.shop) else -1,
                .slot = if (source.slot) |i| num(i) else -1,
                .path = if (q.path != none) num(q.path) else -1,
                .x = pos.x,
                .y = pos.y,
                .cost = source.cost,
                .coverage = source.coverage,
            },
        });
        try list.args.append(list.a, args);
    }

    fn gather(list: *List) !void {
        const m = list.m;
        // A caller may predeclare exact points outside the standard placement grid.
        for (list.config.anchors) |pos| for (m.catalog.grid, 0..) |grid, i| {
            const id: u32 = @intCast(i);
            for (grid) |site| {
                if (site.pos.x == pos.x and site.pos.y == pos.y) break;
            } else {
                _ = m.canBuy(id, pos) catch continue;
                try list.add(.{ .op = @backingInt(sim.Op.place), .shop = id, .pos = pos, .points = 1 }, .{ .cost = m.price(id, pos), .coverage = m.catalog.coverage(id, pos) });
            }
        };
        var banks: usize = 0;
        for (m.towers.items, 0..) |*t, i| {
            if (t.lifted) continue;
            const p = m.profile(t);
            if (p.farm) |f| if (m.data().setup.economy.farms[f].bank != null and t.bank > 0) {
                try list.add(.{ .op = @backingInt(sim.Op.collect), .id = t.id }, .{ .slot = i, .cost = -t.bank });
                banks += 1;
            };
            if (p.aim_ability or p.support.grave or p.support.aim_totem or p.aircraft != null or t.mode == .TargetSelectedPoint or t.mode == .Locked) try list.aim(t, i);
            if (!list.config.controllerOnly) try list.local(t, i);
        }
        if (banks > 0) try list.add(.{ .op = @backingInt(sim.Op.collect) }, .{});
        for (m.abilities.slots.items, 0..) |*slot, i| {
            if (slot.spec.hidden or !slot.usable(m)) continue;
            const owner = towerSlot(m, slot.owner) orelse return error.MissingAbilityOwner;
            try list.cast(&m.towers.items[owner], slot, .{ .slot = owner, .args = .{ .ability = num(i) } });
        }
        if (m.corvus) |*c| {
            const owner = towerSlot(m, c.id) orelse return error.MissingSpirit;
            for (c.book.spells) |*s| if (@import("../towers/heroes/corvus.zig").allowed(c, m, s)) try list.add(.{ .op = @backingInt(sim.Op.spell), .path = s.index }, .{ .slot = owner });
        }
        if (m.geraldo.hero >= 0) try list.items();
        if (!list.config.controllerOnly and m.data().powers.len > 0) try list.powers();
        var offers = @import("../maps/maps.zig").offers(m);
        while (offers.next()) |q| {
            try list.add(.{ .op = @backingInt(q.op), .id = q.id }, .{ .cost = q.price, .object = &q });
        }
        for (list.samples.targets()) |p| try list.add(.{ .op = @backingInt(sim.Op.cursor), .points = 1, .pos = p }, .{});
    }

    fn aim(list: *List, t: *const Tower, i: usize) !void {
        const m = list.m;
        const pairs = t.mode == .PatrolPoints;
        const points = if (pairs) list.samples.targets() else list.samples.all();
        for (points) |p| {
            var q = Action{ .op = @backingInt(sim.Op.aim), .id = t.id, .pos = p, .points = if (pairs) 2 else 1 };
            if (pairs) {
                for (points) |other| {
                    q.second = other;
                    _ = m.aimKind(t, q) catch continue;
                    try list.add(q, .{ .slot = i });
                }
            } else {
                const kind = m.aimKind(t, q) catch continue;
                if (kind == .grave) {
                    const w = &(try list.bound()).world.?;
                    for (w.data.graves) |*g| {
                        if (g.owner != t.id) continue;
                        _ = @import("../towers/necro.zig").destination(g, w, q.pos) catch continue;
                        break;
                    } else continue;
                }
                try list.add(q, .{ .slot = i });
            }
        }
    }

    fn cast(list: *List, t: *const Tower, s: *const Slot, source: Source) !void {
        const m = list.m;
        const validate = @import("../towers/abilities/activate.zig").validate;
        var q = Action{ .op = @backingInt(sim.Op.ability), .id = s.id, .points = s.points() };
        if (s.needsTower()) {
            for (m.towers.items, 0..) |*ally, i| {
                if (!s.accepts(m, ally)) continue;
                q.target = ally.id;
                var row = source;
                row.args.target = num(i);
                if (q.points == 0) {
                    _ = try validate(m, t, s, q);
                    try list.add(q, row);
                } else for (list.samples.all()) |p| {
                    q.pos = p;
                    _ = validate(m, t, s, q) catch continue;
                    try list.add(q, row);
                }
            }
            return;
        }
        switch (q.points) {
            0 => {
                _ = try validate(m, t, s, q);
                try list.add(q, source);
            },
            1 => for (list.samples.all()) |p| {
                q.pos = p;
                _ = validate(m, t, s, q) catch continue;
                try list.add(q, source);
            },
            2 => for (list.samples.targets()) |p| {
                q.pos = p;
                for (list.samples.targets()) |other| {
                    q.second = other;
                    _ = validate(m, t, s, q) catch continue;
                    try list.add(q, source);
                }
            },
            else => return error.InvalidPointCount,
        }
    }

    fn powers(list: *List) !void {
        const inventory = @import("../powers/power_inventory.zig");
        const bot = @import("../powers/techbot.zig");
        const m = list.m;
        for (m.data().powers) |*s| {
            if (!m.powers.available(m, s)) continue;
            var q = Action{ .op = @backingInt(sim.Op.power), .path = @backingInt(s.kind) };
            if (!s.kind.targeted()) {
                try list.add(q, .{});
                continue;
            }
            q.points = 1;
            const samples = if (s.kind == .CashDrop) list.samples.targets() else list.samples.all();
            for (samples) |p| {
                _ = inventory.canUse(m, s, p) catch continue;
                q.pos = p;
                try list.add(q, .{});
            }
        }
        for (m.towers.items, 0..) |*t, i| {
            if (t.techbot == null and !@import("../economy/farmer.zig").links(m, t)) continue;
            if (bot.canLink(m, t, -1)) try list.add(.{ .op = @backingInt(sim.Op.link), .id = t.id }, .{ .slot = i });
            for (m.towers.items, 0..) |*target, j| {
                if (bot.canLink(m, t, target.id)) try list.add(.{ .op = @backingInt(sim.Op.link), .id = t.id, .target = target.id }, .{ .slot = i, .args = .{ .target = num(j) } });
            }
            if (bot.canAmbush(m, t, null)) try list.add(.{ .op = @backingInt(sim.Op.ambush), .id = t.id }, .{ .slot = i });
            for (list.samples.targets()) |p| {
                if (bot.canAmbush(m, t, p)) try list.add(.{ .op = @backingInt(sim.Op.ambush), .id = t.id, .pos = p, .points = 1 }, .{ .slot = i });
            }
        }
    }

    fn items(list: *List) !void {
        const m = list.m;
        const hero = towerSlot(m, m.geraldo.hero) orelse return error.ShopUnavailable;
        const owner = &m.towers.items[hero];
        for (m.geraldo.units.items, 0..) |*unit, i| {
            if (unit.version.selectable and !m.data().no_sell)
                try list.add(.{ .op = @backingInt(sim.Op.sell), .id = unit.id }, .{ .slot = hero, .cost = -unit.sale(m), .args = .{ .unit = num(i) } });
        }
        if (owner.lifted) return;
        for (m.data().geraldo.?.items) |*spec| {
            const id = @backingInt(spec.name);
            if (m.geraldo.stock[id].count == 0 or m.geraldo.level < spec.level or (!spec.between and !m.active)) continue;
            switch (spec.name) {
                .StackOfOldNails, .TubeOfAmazoGlue, .BladeTrap, .ShootyTurret, .CreepyIdol, .RareQuincyActionFigure, .GenieBottle, .PetRabbit, .ParagonPowerTotem => {
                    for (list.samples.all()) |pos| try list.item(hero, id, pos);
                },
                else => {
                    for (list.config.anchors) |pos| try list.item(hero, id, pos);
                    if (spec.name == .RejuvPotion) {
                        if (!contains(list.config.anchors, .{})) try list.item(hero, id, .{});
                    } else {
                        for (m.towers.items) |*t| if (!contains(list.config.anchors, t.pos)) try list.item(hero, id, t.pos);
                        for (m.geraldo.units.items) |*unit| if (unit.version.selectable and !contains(list.config.anchors, unit.pos)) try list.item(hero, id, unit.pos);
                    }
                },
            }
        }
    }

    fn contains(points: []const Vec, p: Vec) bool {
        for (points) |q| if (q.x == p.x and q.y == p.y) return true;
        return false;
    }

    fn item(list: *List, hero: usize, id: u32, pos: Vec) !void {
        const m = list.m;
        const sale = m.geraldo.quote(m, id, pos) catch return;
        var args = Arguments{};
        if (sale.target >= 0) {
            if (towerSlot(m, sale.target)) |i| args.target = num(i) else {
                for (m.geraldo.units.items, 0..) |*u, i| if (u.id == sale.target) {
                    args.unit = num(i);
                    break;
                };
            }
        }
        try list.add(.{ .op = @backingInt(sim.Op.item), .path = id, .pos = pos, .points = 1 }, .{ .slot = hero, .cost = sale.cost, .args = args });
    }

    // Offline operations lacking direct counterparts in the companion.
    fn local(list: *List, t: *const Tower, i: usize) !void {
        const m = list.m;
        const p = m.profile(t);
        if (m.canFocus(t)) try list.add(.{ .op = @backingInt(sim.Op.focus), .id = t.id }, .{ .slot = i });
        if (m.mark_priority and p.marks) try list.add(.{ .op = @backingInt(sim.Op.marked), .id = t.id }, .{ .slot = i });
        var toggle = p.tech != null and p.tech.?.manual;
        if (p.aircraft != null and p.aircraft.?.jet != null) {
            toggle = @import("../towers/grants.zig").find(m, t.id, .flight) == null;
        } else if (p.magus != null) {
            const w = &(try list.bound()).world.?;
            toggle = w.magus != null and w.magus.?.mode != .DrainingOverTime;
        } else for (m.abilities.slots.items) |*s| {
            if (s.owner == t.id and s.spec.toggle != null) {
                toggle = true;
                break;
            }
        }
        if (toggle) try list.add(.{ .op = @backingInt(sim.Op.toggle), .id = t.id }, .{ .slot = i });
        if (m.depositAmount(t)) |amount| {
            if (amount > 0) try list.add(.{ .op = @backingInt(sim.Op.deposit), .id = t.id }, .{ .slot = i, .cost = amount });
        }
        if (p.scrapper) |*spec| {
            const machine = @import("../towers/scrapper.zig");
            if (machine.forTower(try list.bound(), t.id)) |state| {
                const cost = machine.price(spec, state.scrap, m.cash);
                if (cost > 0) try list.add(.{ .op = @backingInt(sim.Op.deposit), .id = t.id }, .{ .slot = i, .cost = cost });
            }
        }
        if (t.handler) |h| {
            const handler = @import("../towers/handler.zig");
            for (h.pets, 0..) |pet, j| {
                if (pet == null or pet.?.parent != null) continue;
                const path: u32 = @intCast(j);
                for (m.towers.items, 0..) |*other, k| if (handler.canMerge(m, t, other, path)) {
                    try list.add(.{ .op = @backingInt(sim.Op.merge), .id = t.id, .target = other.id, .path = path }, .{ .slot = i, .args = .{ .target = num(k) } });
                };
                for (list.samples.all()) |pos| {
                    _ = handler.move(m, t, path, pos) catch continue;
                    try list.add(.{ .op = @backingInt(sim.Op.pet), .id = t.id, .path = path, .pos = pos, .points = 1 }, .{ .slot = i });
                }
            }
        }
        const para = @import("../towers/paragon.zig");
        if (para.offer(m, t)) |offer| {
            for (0..list.config.investments.len + 1) |k| {
                const value = if (k == 0) 0 else list.config.investments[k - 1];
                const cost = @as(f64, offer.cost) + @as(f64, @floatFromInt(value));
                if (cost > m.cash) continue;
                const estimate = para.predict(m, t, offer, value);
                try list.add(.{ .op = @backingInt(sim.Op.paragon), .id = t.id, .path = value }, .{ .slot = i, .cost = num(cost), .args = .{ .degree = num(estimate.degree) } });
            }
        }
    }
};
