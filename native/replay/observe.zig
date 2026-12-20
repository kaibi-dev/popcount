//! Stable numeric views for replay, training, and the companion adapter.
//! Pointers are borrowed through the next read, mutation, reset or drop.
const std = @import("std");
const model = @import("../catalog/model.zig");
const Phoenix = @import("../towers/subtower.zig").Phoenix;
const Match = @import("../sim/match.zig").Match;
const Vec = @import("../core/track.zig").Vec;

pub const Enemy = extern struct {
    id: u32,
    layer: u32,
    path: u32,
    hp: u32,
    pos: Vec,
    distance: f32,
    leak: f32,
    speed: f32,
    camo: u32,
};
pub const Shot = extern struct {
    owner: i64,
    id: u32,
    pos: Vec,
    pierce: f32,
};
pub const Frame = extern struct {
    cash: f64,
    lives: f64,
    shield: f64,
    draws: u64,
    fires: u64,
    next_id: i64,
    tick: u32,
    clock: u32,
    frame: u32,
    round: u32,
    phase: u32,
    active: u32,
    next_bloon: u32,
    next_shot: u32,
    bloons: [*]const Enemy,
    shots: [*]const Shot,
    weapons: [*]const [2]u32,
    bloon_count: usize,
    shot_count: usize,
    fire_count: usize,
    ice: u32,

    // Evidence checks read the actors and fire clocks directly. They need
    // the same counts as the ABI, without materializing the ABI arrays.
    pub fn counts(m: *const Match) Frame {
        var f = Frame{
            .cash = m.cash,
            .lives = m.lives,
            .shield = m.shield,
            .draws = m.rng.draws,
            .fires = m.frames_fired,
            .next_id = m.next_id,
            .tick = m.tick,
            .clock = m.clock,
            .frame = m.frame,
            .round = m.number,
            .phase = @backingInt(m.phase),
            .active = @intFromBool(m.active),
            .next_bloon = m.next_bloon,
            .next_shot = m.next_shot,
            .bloons = &.{},
            .shots = &.{},
            .weapons = &.{},
            .bloon_count = 0,
            .shot_count = 0,
            .fire_count = 0,
            .ice = @intFromBool(m.dynamicTerrain()),
        };
        if (m.world) |*w| {
            f.fire_count = w.fires.items.len;
            f.bloon_count = w.bloons.items.len;
            f.shot_count = w.shots.items.len;
            for (w.economy.pickups.items) |p| f.shot_count += @intFromBool(p.trap != null and p.drop == null and p.projectile != null);
        }
        return f;
    }

    pub fn read(m: *Match, entities: bool) !Frame {
        _ = m.output.reset(.retain_capacity);
        const a = m.output.allocator();
        var f = counts(m);
        if (m.world) |*w| {
            // Keep the two-word ABI while the independent checker also
            // reads the emission clock saved with each firing event.
            const weapons = try a.alloc([2]u32, w.fires.items.len);
            for (weapons, w.fires.items) |*dest, fire| dest.* = .{ fire.rate, @bitCast(fire.offset) };
            f.weapons = weapons.ptr;
            if (entities) {
                const enemies = try a.alloc(Enemy, f.bloon_count);
                const shots = try a.alloc(Shot, f.shot_count);
                for (w.bloons.items, enemies) |*b, *out| {
                    const layer = &w.data.layers[b.layer];
                    // GetModifiedTotalLeakDamage (12f1d70) reports the
                    // current step's full effective health (1306860).
                    // Leaked (12f2f80) uses a separate model damage value.
                    out.* = .{ .id = b.id, .layer = b.layer, .path = b.path, .hp = b.health(), .pos = b.pos, .distance = b.distance, .leak = @floatFromInt(layer.below +| layer.hp), .speed = (b.speed orelse layer.speed) * b.zone_scale, .camo = @intFromBool(layer.camo) };
                }
                for (w.shots.items, shots[0..w.shots.items.len]) |*p, *out| {
                    const slot = w.data.weapons[p.weapon];
                    out.* = .{ .id = p.id, .owner = if (w.cycles[p.weapon].plane) |plane| plane.key else Phoenix.weaponOwner(slot, w.data.aircraft), .pos = p.pos, .pierce = p.pierce };
                }
                // An EatBloon pickup remains a live projectile while its
                // lifetime, collection and salvage run in the economy.
                // Supply pickups already have independent shot actors.
                var next = w.shots.items.len;
                for (w.economy.pickups.items) |p| {
                    if (p.trap == null or p.drop != null) continue;
                    const full = p.projectile orelse continue;
                    shots[next] = .{ .id = full.id, .owner = p.owner, .pos = p.pos, .pierce = full.model.pierce };
                    next += 1;
                }
                f.bloons = enemies.ptr;
                f.shots = shots.ptr;
            }
        }
        return f;
    }
};

const Offer = struct { path: u32, tier: u32, cost: f32, unlocked: bool = true, blocked: bool };
const Tower = struct {
    id: i64,
    owner: i64,
    tower: []const u8,
    model: []const u8,
    tiers: [3]u32,
    x: f32,
    y: f32,
    height: ?f32 = null,
    worth: f32,
    sellFor: f32,
    canSell: bool,
    range: f32,
    camo: bool,
    damageDealt: u64,
    pops: u64,
    cashEarned: f64,
    target: ?model.Target,
    targets: []const model.Target,
    upgrades: []const Offer,
    paragon: ?@import("../towers/paragon.zig").State = null,
    paragonCost: ?f32 = null,
    predictedDegree: ?u32 = null,
    items: ?@import("../powers/consumables.zig").Buffs = null,
    techbot: ?@import("../powers/techbot.zig").Device = null,
    farmLink: ?i64 = null,
    totemRounds: ?u32 = null,
    hero: ?@import("../towers/heroes/hero.zig").Observation = null,
    focused: ?bool = null,
    prioritiseMarked: ?bool = null,
    scrap: ?f32 = null,
    ammo: ?u32 = null,
    deposit: ?f32 = null,
    vengeful: ?bool = null,
    stunned: bool = false,
    bank: ?f32 = null,
};

pub fn phoenixTower(m: *const Match, t: *const @import("../sim/match.zig").Tower, child: Phoenix) Tower {
    const ball = std.mem.eql(u8, child.model_name, Phoenix.ball);
    const reach = if (ball) blk: {
        const chosen = @import("../towers/support.zig").Selection.choose(m, t);
        break :blk chosen.supportedRange(9_999_999, 9_999_999);
    } else if (child.summoned == null) 50 else m.profile(t).range;
    return .{
        .id = child.key(t.id),
        .owner = m.data().player,
        .tower = if (ball) "BallOfLight-Tower" else child.model_name,
        .model = child.model_name,
        .tiers = .{ 0, 0, 0 },
        .x = child.pos.x,
        .y = child.pos.y,
        .height = 250,
        .worth = 0,
        .sellFor = 0,
        .canSell = false,
        .range = reach,
        .camo = m.canTargetCamo(t),
        .damageDealt = child.damage,
        .pops = child.pops,
        .cashEarned = child.earned,
        .target = child.target,
        .targets = if (ball) m.profile(t).targets else &.{},
        .upgrades = &.{},
    };
}

pub fn state(m: *Match) ![]const u8 {
    _ = m.output.reset(.retain_capacity);
    const a = m.output.allocator();
    const d = m.data();
    const list = try a.alloc(Tower, m.towers.items.len + Phoenix.count(m));
    var child_index = m.towers.items.len;
    for (m.towers.items, list[0..child_index]) |*t, *out| {
        const p = m.profile(t);
        const stored: ?f32 = if (p.scrapper != null and p.scrapper.?.storage)
            if (@import("../towers/scrapper.zig").forTower(m, t.id)) |s| s.scrap else 0
        else
            null;
        const upgrades = if (p.hero == null) p.upgrades else &.{};
        const offers = try a.alloc(Offer, upgrades.len);
        for (upgrades, offers) |u, *o| {
            const q = m.upgradeOffer(t, u.path);
            o.* = .{ .path = u.path, .tier = t.tiers[u.path] + 1, .cost = if (q) |r| r.cost else u.cost, .blocked = q == null };
        }
        const banking = if (p.farm) |id| d.setup.economy.farms[id].bank != null else false;
        out.* = .{
            .id = t.id,
            .owner = d.player,
            .tower = d.shop[t.shop].name,
            .model = m.modelName(t),
            .paragon = t.paragon,
            .paragonCost = if (@import("../towers/paragon.zig").offer(m, t)) |q| q.cost else null,
            .predictedDegree = if (@import("../towers/paragon.zig").offer(m, t)) |q| @import("../towers/paragon.zig").predict(m, t, q, 0).degree else null,
            .items = if (d.geraldo != null) t.items else null,
            .techbot = t.techbot,
            .farmLink = if (t.farm_link >= 0) t.farm_link else null,
            .totemRounds = t.totem_rounds,
            .hero = @import("../towers/heroes/hero.zig").observe(m, t),
            .tiers = t.tiers,
            .x = t.pos.x,
            .y = t.pos.y,
            .height = if (d.surfaces.len > 0) t.terrain.height else null,
            .scrap = stored,
            .ammo = if (t.magazine) |mag| mag.remaining else null,
            .deposit = if (stored) |qty| @import("../towers/scrapper.zig").price(&p.scrapper.?, qty, m.cash) else m.depositAmount(t),
            .prioritiseMarked = if (m.mark_priority and p.marks) t.prefer_marked else null,
            .focused = if (p.sky != null and p.sky.?.focus != null) t.focus else null,
            .worth = t.worth,
            .sellFor = t.sale(d.sell),
            .canSell = @import("../boss/towers.zig").canSell(m, t),
            .stunned = @import("../boss/towers.zig").stunned(m, t),
            .range = m.effectiveRange(t),
            .camo = m.canTargetCamo(t),
            .damageDealt = t.damage,
            .pops = t.pops,
            .cashEarned = t.earned,
            .target = t.mode,
            .targets = t.modesFor(p),
            .upgrades = offers,
            .bank = if (banking) t.bank else null,
            .vengeful = if (p.temple != null) t.temple.vengeful else null,
        };
        if (t.phoenix) |child| {
            list[child_index] = phoenixTower(m, t, child);
            child_index += 1;
        }
    }
    for (m.abilities.children.items) |c| {
        if (c.pending) continue;
        if (c.phoenix) |child| {
            list[child_index] = phoenixTower(m, m.tower(c.owner) orelse return error.MissingAbilityOwner, child);
            child_index += 1;
        }
    }
    const prices = try a.alloc(f32, d.shop.len);
    for (prices, 0..) |*price, i| price.* = m.price(@intCast(i), .{});
    return std.json.Stringify.valueAlloc(a, .{
        .map = d.map,
        .player = d.player,
        .round = m.number,
        .endRound = d.end,
        .phase = m.phase,
        .terminal = m.phase != .playing,
        .active = m.active,
        .tick = m.tick,
        .frame = m.frame,
        .lives = m.lives,
        .shield = m.shield,
        .availableCash = m.cash,
        .towers = list,
        .abilities = try abilities(m, a),
        .obstacles = try @import("../maps/maps.zig").observe(m, a),
        .gizmos = try @import("../maps/map_controls.zig").observe(m, a),
        .geraldo = try m.geraldo.observe(m, a),
        .powers = try @import("../powers/power_inventory.zig").observe(m, a),
        .magus = if (m.world) |*w| if (w.magus) |*s| s.observation() else null else null,
        .corvus = if (m.corvus) |*manager| try @import("../towers/heroes/corvus.zig").observe(manager, m, a) else null,
        .stock = m.stock,
        .prices = prices,
    }, .{});
}

const Ability = struct {
    id: i64,
    tower: i64,
    name: []const u8,
    ready: bool,
    addedViaUpgrade: ?[]const u8,
    canActivateBetweenRounds: bool,
    livesCost: f32,
    enabled: bool,
    active: bool,
    passive: bool,
    usable: bool,
    remaining: f32,
    cooldown: f32,
    charges: u32,
    input: ?[]const u8,
    validTowers: ?[]const i64 = null,
    points: ?u32 = null,
    range: ?f32 = null,
    pathRange: ?f32 = null,
    deployment: ?[]const u8 = null,
    redeploy: bool = false,
    unsupported: ?[]const []const u8 = null,
};

fn abilities(m: *const Match, a: std.mem.Allocator) ![]const Ability {
    var result: std.ArrayList(Ability) = .empty;
    for (m.abilities.slots.items) |*slot| {
        const s = slot.spec;
        if (!slot.visible(m)) continue;
        const timer = slot.timer;
        const factor = @import("../towers/abilities/ability.zig").scale(&timer, if (m.world) |*w| w else null);
        const tapped = slot.needsTower();
        const redeploy = slot.effect(.redeploy) != null;
        const pickup = slot.effect(.doorGunner) != null;
        const deploy = slot.effect(.deployCargo) != null;
        const passenger = if (deploy) @import("../towers/air/door_gunner.zig").cargo(m, m.tower(slot.owner).?) else null;
        const point = slot.points();
        var targets: std.ArrayList(i64) = .empty;
        if (tapped) for (m.towers.items) |*t| {
            if (slot.accepts(m, t)) try targets.append(a, t.id);
        };
        try result.append(a, .{
            .id = slot.id,
            .tower = slot.owner,
            .name = s.name,
            .ready = slot.ready(m),
            .addedViaUpgrade = s.addedViaUpgrade,
            .canActivateBetweenRounds = s.between,
            .livesCost = s.cost,
            .enabled = timer.enabled,
            .active = slot.active(m),
            .passive = s.passive.len != 0,
            .usable = slot.usable(m),
            .remaining = (factor * timer.remaining) * (1.0 / 60.0),
            .cooldown = factor * s.cooldown,
            .charges = timer.charges,
            .redeploy = redeploy,
            .input = if (pickup) "DoorGunnerInput" else if (deploy) "DeployInput" else if (redeploy) "RedeployInput" else if (slot.effect(.sacrifice) != null) "BloodSacrificeInput" else if (tapped) "OverclockInput" else if (slot.effect(.sequence) != null) "SubTowerDeployInput" else if (point == 2) "ParagonCarpetBombSelectMultiPoint" else if (point > 0) "RepositionTowerInput" else null,
            .deployment = if (passenger) |held| m.profile(held).name else null,
            .range = if (deploy) 0 else null,
            .validTowers = if (tapped) targets.items else null,
            .points = if (point > 0) point else null,
            .unsupported = if (s.supported()) null else if (s.missing.len != 0) s.missing else &.{"No executable ability behaviors"},
        });
    }
    return result.items;
}
