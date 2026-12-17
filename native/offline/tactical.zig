//! Optional tactical observations. The old round ABI remains usable with
//! its original strides. Every numeric row here contains only f32 columns.
const std = @import("std");
const sim = @import("../sim/match.zig");
const Match = sim.Match;
const model = @import("../catalog/model.zig");
const base = @import("../actions/decisions.zig");
const num = base.num;
const candidates = @import("../actions/candidates.zig");
const Config = candidates.Config;
const Vec = @import("../core/track.zig").Vec;
const Allocator = std.mem.Allocator;
const none = model.none;

pub const Options = extern struct {
    anchors: ?[*]const Vec,
    investments: ?[*]const u32,
    anchor_count: u32,
    investment_count: u32,
    controller_only: u32,

    pub fn config(opts: ?*const Options) !Config {
        const v = opts orelse return .{};
        if (v.controller_only > 1 or
            v.anchor_count > @import("../maps/grid.zig").Samples.max_anchors or
            v.investment_count > Config.max_investments or
            (v.anchor_count > 0 and v.anchors == null) or
            (v.investment_count > 0 and v.investments == null)) return error.InvalidOptions;
        const result = Config{
            .anchors = if (v.anchors) |ptr| ptr[0..v.anchor_count] else &.{},
            .investments = if (v.investments) |ptr| ptr[0..v.investment_count] else &.{},
            .controllerOnly = v.controller_only != 0,
        };
        try result.validate();
        return result;
    }
};

pub const Live = extern struct {
    frame: f32,
    clock: f32,
    cursor: f32,
    x: f32,
    y: f32,
    mana: f32,
    draining: f32,
    rabbits: f32,
    magus_mana: f32,
    magus_mode: f32,
};
pub const Control = extern struct {
    focus: f32,
    marked: f32,
    pursuit: f32,
    lifted: f32,
    points: f32,
    x: f32,
    y: f32,
    x2: f32,
    y2: f32,
    degree: f32,
    ready_in: f32,
    scrap: f32,
    stone: f32,
    pickles: f32,
    potion: f32,
    fertilizer: f32,
};
pub const Ability = extern struct {
    slot: f32,
    index: f32,
    ready: f32,
    enabled: f32,
    toggled: f32,
    active: f32,
    usable: f32,
    passive: f32,
    hidden: f32,
    supported: f32,
    charges: f32,
    cooldown: f32,
    remaining: f32,
    between: f32,
    lives: f32,
    tower: f32,
    points: f32,
};
pub const Enemy = extern struct {
    layer: f32,
    path: f32,
    hp: f32,
    x: f32,
    y: f32,
    distance: f32,
    left: f32,
    leak: f32,
    speed: f32,
    camo: f32,
    moab: f32,
    lead: f32,
    frozen: f32,
    invulnerable: f32,
};
pub const Projectile = extern struct {
    slot: f32,
    x: f32,
    y: f32,
    dx: f32,
    dy: f32,
    radius: f32,
    pierce: f32,
    ttl: f32,
};
pub const Item = extern struct {
    item: f32,
    cost: f32,
    level: f32,
    stock: f32,
    max: f32,
    purchases: f32,
    available: f32,
    replenish: f32,
};
pub const Unit = extern struct {
    slot: f32,
    parent: f32,
    item: f32,
    x: f32,
    y: f32,
    rounds: f32,
    sale: f32,
    power: f32,
    stone: f32,
    pickles: f32,
    potion: f32,
    fertilizer: f32,
};
pub const Spell = extern struct {
    spell: f32,
    level: f32,
    cost: f32,
    active: f32,
    usable: f32,
    cooldown: f32,
    remaining: f32,
};
pub const Pet = extern struct {
    slot: f32,
    path: f32,
    parent: f32,
    power: f32,
    required: f32,
    maximum: f32,
    x: f32,
    y: f32,
};
pub const Object = extern struct {
    x: f32,
    y: f32,
    price: f32,
    usable: f32,
    remaining: f32,
};

fn owner(m: *const Match, id: i64) f32 {
    return if (candidates.towerSlot(m, id)) |i| num(i) else -1;
}

pub const Power = extern struct {
    power: f32,
    shop: f32,
    stock: f32,
    price: f32,
    between: f32,
    available: f32,
    remaining: f32,
};
pub const Device = extern struct {
    slot: f32,
    linked: f32,
    radius: f32,
    ambush: f32,
    x: f32,
    y: f32,
    rounds: f32,
    linked2: f32,
    linked3: f32,
    manual: f32,
    points: f32,
    extra_points: [5]Vec,
    peels: f32,
    reduction_due: f32,
};
pub const Drop = extern struct {
    x: f32,
    y: f32,
    amount: f32,
    delay: f32,
    remaining: f32,
};

// Keep both ABI 4 view strides stable. Read the optional tables alongside
// an existing view without resetting its backing arena.
pub const PowerView = extern struct {
    powers: [*]const Power = &.{},
    devices: [*]const Device = &.{},
    drops: [*]const Drop = &.{},
    power_count: u32 = 0,
    device_count: u32 = 0,
    drop_count: u32 = 0,

    pub fn read(m: *Match) !PowerView {
        const inv = @import("../powers/power_inventory.zig");
        const specs = m.data().powers;
        if (specs.len == 0) return .{};
        const a = m.output.allocator();
        const rows = try a.alloc(Power, specs.len);
        for (rows, specs) |*r, *s| r.* = .{
            .power = num(s.kind),
            .shop = if (s.shop) |id| num(id) else -1,
            .stock = num(m.powers.stock[@backingInt(s.kind)]),
            .price = num(s.price),
            .between = num(s.between),
            .available = num(m.powers.available(m, s)),
            .remaining = num(inv.remaining(m, s.kind)),
        };
        var devices: std.ArrayList(Device) = .empty;
        for (m.towers.items, 0..) |*t, i| {
            const profile = m.profile(t);
            if (t.techbot == null and t.totem_rounds == null and profile.farmer == null) continue;
            const bot = t.techbot orelse @import("../powers/techbot.zig").Device{};
            var peels: f32 = 0;
            if (profile.farmer != null and profile.farmer.?.peels > 0) if (m.world) |*w| {
                for (w.data.economy.accounts, w.economy.balances) |account, balance| if (account.owner == t.id) {
                    peels = num(balance.peels);
                    break;
                };
            };
            const timer = if (profile.tech) |q| q.timer else 0;
            const p = bot.zone orelse Vec{};
            try devices.append(a, .{
                .slot = num(i),
                .linked = owner(m, if (profile.farmer != null) t.farm_link else bot.linked),
                .linked2 = owner(m, bot.extra[0]),
                .linked3 = owner(m, bot.extra[1]),
                .manual = num(bot.manual),
                .points = num(bot.count),
                .extra_points = bot.sentries,
                .peels = peels,
                .reduction_due = if (timer == 0 or bot.linked < 0) -1 else num((bot.last +| timer +| 1) -| m.tick),
                .radius = bot.radius,
                .ambush = num(bot.zone != null),
                .x = p.x,
                .y = p.y,
                .rounds = if (t.totem_rounds) |n| num(n) else -1,
            });
        }
        var drops: std.ArrayList(Drop) = .empty;
        if (m.world) |*w| for (w.economy.pickups.items) |*p| {
            if (p.owner != inv.owner or p.drop == null) continue;
            const q = p.drop.?.pickup;
            try drops.append(a, .{
                .x = p.pos.x,
                .y = p.pos.y,
                .amount = p.value,
                .delay = num(q.delay -| p.age),
                .remaining = num(q.duration -| p.age),
            });
        };
        return .{
            .powers = rows.ptr,
            .power_count = @intCast(rows.len),
            .devices = devices.items.ptr,
            .device_count = @intCast(devices.items.len),
            .drops = drops.items.ptr,
            .drop_count = @intCast(drops.items.len),
        };
    }
};

fn parent(m: *const Match, id: i64) f32 {
    for (m.geraldo.units.items, 0..) |*u, i| if (u.id == id) return num(i);
    return -1;
}

fn controls(m: *Match, a: Allocator) ![]const Control {
    const rows = try a.alloc(Control, m.towers.items.len);
    for (rows, m.towers.items) |*r, *t| {
        const first = if (t.point_count > 0) t.waypoints[0] else t.pointer.point orelse Vec{};
        const second = if (t.point_count == 2) t.waypoints[1] else Vec{};
        const scrap = if (m.profile(t).scrapper != null) @import("../towers/scrapper.zig").forTower(m, t.id) else null;
        r.* = .{
            .focus = num(t.focus),
            .marked = num(t.prefer_marked),
            .pursuit = num(t.pursuit),
            .lifted = num(t.lifted),
            .points = if (t.point_count > 0) num(t.point_count) else num(t.pointer.point != null),
            .x = first.x,
            .y = first.y,
            .x2 = second.x,
            .y2 = second.y,
            .degree = if (t.paragon) |p| num(p.value.degree) else 0,
            .ready_in = num(t.ready -| m.tick),
            .scrap = if (scrap) |s| s.scrap else -1,
            .stone = num(t.items.stone.rounds),
            .pickles = num(t.items.pickles.rounds),
            .potion = num(t.items.potion.rounds),
            .fertilizer = num(t.items.fertilizer.rounds),
        };
    }
    return rows;
}

fn abilityRows(m: *const Match, a: Allocator) ![]const Ability {
    const rows = try a.alloc(Ability, m.abilities.slots.items.len);
    for (m.abilities.slots.items, rows) |*s, *r| {
        const i = candidates.towerSlot(m, s.owner) orelse return error.MissingAbilityOwner;
        const cfg = s.spec;
        const t = &m.towers.items[i];
        const scale = @import("../towers/abilities/ability.zig").scale(&s.timer, if (m.world) |*w| w else null);
        const index = for (m.profile(t).abilities, 0..) |*known, k| {
            if (known == cfg or std.mem.eql(u8, known.key, cfg.key)) break num(k);
        } else return error.UnknownAbility;
        r.* = .{
            .slot = num(i),
            .index = index,
            .ready = num(s.ready(m)),
            .enabled = num(s.timer.enabled),
            .toggled = num(s.toggled),
            .active = num(s.active(m)),
            .usable = num(s.visible(m) and s.usable(m)),
            .passive = num(cfg.passive.len > 0),
            .hidden = num(!s.visible(m)),
            .supported = num(cfg.supported()),
            .charges = num(s.timer.charges),
            .cooldown = scale * num(s.timer.cooldown),
            .remaining = scale * s.timer.remaining,
            .between = num(cfg.between),
            .lives = cfg.cost,
            .tower = num(s.needsTower()),
            .points = num(s.points()),
        };
    }
    return rows;
}

fn petRows(m: *const Match, a: Allocator) ![]const Pet {
    var rows: std.ArrayList(Pet) = .empty;
    for (m.towers.items, 0..) |*t, i| if (t.handler) |h| {
        for (h.pets, 0..) |maybe, j| {
            const pet = maybe orelse continue;
            const spec = m.profile(t).handler.?.spec(@intCast(j)) orelse return error.InvalidPet;
            const pos = if (pet.selected) |s| s.point else pet.pos;
            try rows.append(a, .{
                .slot = num(i),
                .path = num(j),
                .parent = if (pet.parent) |id| owner(m, id) else -1,
                .power = num(pet.power),
                .required = num(pet.required),
                .maximum = num(spec.maximum),
                .x = pos.x,
                .y = pos.y,
            });
        }
    };
    return rows.items;
}

pub const View = extern struct {
    core: base.View,
    live: Live,
    controls: [*]const Control,
    arguments: [*]const candidates.Arguments,
    abilities: [*]const Ability,
    bloons: [*]const Enemy = &.{},
    projectiles: [*]const Projectile = &.{},
    items: [*]const Item = &.{},
    units: [*]const Unit = &.{},
    spells: [*]const Spell = &.{},
    pets: [*]const Pet,
    objects: [*]const Object,
    argument_count: u32,
    ability_count: u32,
    bloon_count: u32 = 0,
    projectile_count: u32 = 0,
    item_count: u32 = 0,
    unit_count: u32 = 0,
    spell_count: u32 = 0,
    pet_count: u32,
    object_count: u32,

    pub fn read(m: *Match, config: Config) !View {
        _ = m.output.reset(.retain_capacity);
        const a = m.output.allocator();
        const extra = try candidates.List.build(m, config, a);
        const v = try base.View.prepare(m, true, extra.choices);
        const abs = try abilityRows(m, a);
        const pets = try petRows(m, a);
        const obstacles = try @import("../maps/maps.zig").observe(m, a);
        const gizmos = try @import("../maps/map_controls.zig").observe(m, a);
        const objects = try a.alloc(Object, obstacles.len + gizmos.len);
        for (objects[0..obstacles.len], obstacles) |*out, o| out.* = .{ .x = o.x, .y = o.y, .price = o.price, .usable = num(o.canUse), .remaining = num(o.remaining) };
        for (objects[obstacles.len..], gizmos, m.maps.controls) |*out, o, state| out.* = .{
            .x = o.x,
            .y = o.y,
            .price = num(o.price),
            .usable = num(o.canUse),
            .remaining = num(state.ready -| m.clock),
        };
        // Objects which are unaffordable or already being removed remain
        // visible and still occupy a row in the map table.
        for (extra.choices, extra.args) |candidate, *args| {
            const q = candidate.action;
            const op: sim.Op = @fromBackingInt(q.op);
            args.object = switch (op) {
                .remove => for (obstacles, 0..) |o, i| {
                    if (o.id == q.id) break num(i);
                } else return error.UnknownMapObject,
                .gizmo => for (gizmos, obstacles.len..) |o, i| {
                    if (o.id == q.id) break num(i);
                } else return error.UnknownMapObject,
                else => continue,
            };
        }
        const cursor = m.cursor orelse Vec{};
        var out = View{
            .core = v,
            .live = .{
                .frame = num(m.frame),
                .clock = num(m.clock),
                .cursor = num(m.cursor != null),
                .x = cursor.x,
                .y = cursor.y,
                .mana = -1,
                .draining = 0,
                .rabbits = num(m.geraldo.rabbits),
                .magus_mana = -1,
                .magus_mode = -1,
            },
            .controls = (try controls(m, a)).ptr,
            .arguments = extra.args.ptr,
            .argument_count = @intCast(extra.args.len),
            .abilities = abs.ptr,
            .ability_count = @intCast(abs.len),
            .pets = pets.ptr,
            .pet_count = @intCast(pets.len),
            .objects = objects.ptr,
            .object_count = @intCast(objects.len),
        };
        if (m.world) |*w| {
            const enemies = try a.alloc(Enemy, w.bloons.items.len);
            const shots = try a.alloc(Projectile, w.shots.items.len);
            for (enemies, w.bloons.items) |*row, *b| {
                const layer = w.data.layers[b.layer];
                row.* = .{
                    .layer = num(b.layer),
                    .path = num(b.path),
                    .hp = num(b.health()),
                    .x = b.pos.x,
                    .y = b.pos.y,
                    .distance = b.distance,
                    .left = w.data.paths[b.path].remaining(b.distance),
                    .leak = layer.leak,
                    .speed = (b.speed orelse layer.speed) * b.zone_scale * b.track_speed * w.map_speed,
                    .camo = num(layer.camo and !b.revealed),
                    .moab = num(layer.moab),
                    .lead = num(layer.lead),
                    .frozen = num(b.frozen),
                    .invulnerable = num(b.invulnerable),
                };
            }
            for (shots, w.shots.items) |*r, *p| r.* = .{
                .slot = owner(m, w.data.weapons[p.weapon].owner),
                .x = p.pos.x,
                .y = p.pos.y,
                .dx = p.dir.x * p.step,
                .dy = p.dir.y * p.step,
                .radius = p.radius,
                .pierce = p.pierce,
                .ttl = num(p.ttl),
            };
            out.bloons = enemies.ptr;
            out.bloon_count = @intCast(enemies.len);
            out.projectiles = shots.ptr;
            out.projectile_count = @intCast(shots.len);
            if (w.magus) |s| {
                out.live.magus_mana = num(s.mana);
                out.live.magus_mode = num(s.mode);
            }
        }
        if (m.corvus) |*c| {
            out.live.mana = num(c.spells.mana);
            out.live.draining = num(c.spells.draining);
            const spells = try a.alloc(Spell, c.book.spells.len);
            for (spells, c.book.spells) |*r, *s| {
                const current = c.spells.timers[s.index];
                r.* = .{
                    .spell = num(s.index),
                    .level = num(s.level),
                    .cost = num(s.cost),
                    .active = num(current.left != 0),
                    .usable = num(@import("../towers/heroes/corvus.zig").allowed(c, m, s)),
                    .cooldown = num(current.cooldown),
                    .remaining = if (current.left == none) -1 else num(current.left),
                };
            }
            out.spells = spells.ptr;
            out.spell_count = @intCast(spells.len);
        }
        if (try m.geraldo.observe(m, a)) |g| {
            const items = try a.alloc(Item, g.items.len);
            const units = try a.alloc(Unit, g.units.len);
            for (items, g.items) |*r, i| r.* = .{
                .item = num(i.item),
                .cost = i.cost,
                .level = num(i.level),
                .stock = num(i.stock),
                .max = num(i.max),
                .purchases = num(i.purchases),
                .available = num(i.available),
                .replenish = if (i.replenishRound) |n| num(n) else -1,
            };
            for (units, g.units) |*r, u| r.* = .{
                .slot = owner(m, u.owner),
                .parent = parent(m, u.owner),
                .item = num(u.item),
                .x = u.x,
                .y = u.y,
                .rounds = num(u.rounds),
                .sale = u.sell orelse -1,
                .power = u.power,
                .stone = num(u.buffs.stone.rounds),
                .pickles = num(u.buffs.pickles.rounds),
                .potion = num(u.buffs.potion.rounds),
                .fertilizer = num(u.buffs.fertilizer.rounds),
            };
            out.items = items.ptr;
            out.item_count = @intCast(items.len);
            out.units = units.ptr;
            out.unit_count = @intCast(units.len);
        }
        return out;
    }
};

/// Serialize the execution table for an explicit controller request.
/// The policy rows intentionally omit instance IDs and wire names.
pub fn actions(m: *Match, config: Config) ![]const u8 {
    const v = (try View.read(m, config)).core;
    const a = m.output.allocator();
    const Decision = @import("../actions/command.zig").Decision;
    const list = try a.alloc(Decision, v.count);
    for (list, v.actions[0..v.count]) |*row, q| row.* = Decision.from(m.data(), q);
    return std.json.Stringify.valueAlloc(a, list, .{ .emit_null_optional_fields = false });
}

/// Optional sweep diagnostic. Each exercised wire action runs on its own
/// fork so the audit cannot change the combat baseline or cooldown order.
pub const Audit = struct {
    masks: usize = 0,
    candidates: usize = 0,
    applied: usize = 0,
    kinds: u32 = 0,

    pub fn merge(a: *Audit, b: Audit) void {
        a.masks += b.masks;
        a.candidates += b.candidates;
        a.applied += b.applied;
        a.kinds |= b.kinds;
    }

    pub fn summary(a: Audit) struct { masks: usize, candidates: usize, applied: usize, operations: u32 } {
        return .{ .masks = a.masks, .candidates = a.candidates, .applied = a.applied, .operations = @popCount(a.kinds) };
    }

    pub fn check(a: *Audit, source: *const Match) !void {
        const m = try source.fork();
        defer m.destroy();
        for (m.abilities.slots.items) |*slot| slot.timer.remaining = 0;
        const v = try View.read(m, .{});
        const c = v.core;
        if (c.count == 0 or v.argument_count > c.count) return error.EmptyPolicy;
        const Decision = @import("../actions/command.zig").Decision;
        const count = @typeInfo(sim.Op).@"enum".field_names.len;
        var seen: [count]?i64 = @splat(null);
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        for (c.actions[0..c.count], c.choices[0..c.count]) |q, r| {
            const op: sim.Op = @fromBackingInt(q.op);
            if (r.op != num(q.op) or !std.math.isFinite(r.cost)) return error.InvalidChoice;
            // Sample coordinate families once. Changing the spell, item,
            // upgrade path or ability ID represents a distinct operation.
            const key: i64 = switch (op) {
                .spell, .item, .upgrade, .pet, .merge => q.path,
                .ability => q.id,
                else => 0,
            };
            if (seen[q.op] == key) continue;
            seen[q.op] = key;
            errdefer std.log.err("Rejected policy action {s} on {s}", .{ @tagName(op), m.profile(&m.towers.items[0]).name });
            _ = arena.reset(.retain_capacity);
            const alloc = arena.allocator();
            const raw = try std.json.Stringify.valueAlloc(alloc, Decision.from(m.data(), q), .{ .emit_null_optional_fields = false });
            const decoded = try @import("micro.zig").decode(alloc, m.data(), try @import("../ingest/json.zig").Node.parse(alloc, raw));
            if (!std.meta.eql(decoded, q)) return error.ChangedAction;
            const branch = try m.fork();
            defer branch.destroy();
            try branch.apply(decoded);
            if (op == .ability or op == .item or op == .spell) try branch.advance(1, true);
            a.kinds |= @as(u32, 1) << @intCast(q.op);
            a.applied += 1;
        }
        a.candidates += c.count;
        a.masks += 1;
    }
};
