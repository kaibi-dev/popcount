//! Attacks, grapples, supplies and deployments started by an active ability.
const std = @import("std");
const out = @import("output.zig");
const graph = @import("graph.zig");
const resolve = @import("resolve.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;
const zero = graph.Value{ .int = 0 };

pub fn frames(b: Record, key: Text) !i32 {
    return @max(0, try b.frames(key));
}

fn append(c: *const Compiler, group: *Node, model: Record, marking: bool) !bool {
    const a = c.a;
    var attack = try c.attack(model, marking);
    if (marking) try out.put(a, &attack, "disabled", false);
    const modes = attack.get("behaviors");
    if (try modes.hasString("RandomPositionBasicModel")) return false;
    const moab = try modes.hasString("TargetMoabModel");
    const track = attack.get("trackOffset").exists();
    const target: Text = if (track) "Track" else if (moab or try modes.hasString("TargetStrongModel")) "Strong" else "First";
    if (track or try attack.read(i32, "framesBeforeRetarget") <= 0) try out.put(a, &attack, "framesBeforeRetarget", 0);
    const tower = try out.node(a, .{ .targets = .{target}, .range = model.value("range"), .isGlobalRange = try model.number("range") >= 400 });
    var it = try model.children("weapons");
    for (try attack.items("weapons")) |source| {
        const raw = try it.next() orelse return error.MissingWeapon;
        var w = try out.copy(a, source);
        if (marking) try out.put(a, &w, "behaviors", try out.without(a, source.get("behaviors"), "MarkedToPopProjectileBehaviorModel"));
        if (try raw.behavior("DamageUpPerAbilityActivateModel")) |counter| {
            if (!counter.value("abilityName").is("") or try (try raw.require("projectile")).behavior("DamageUpPerAbilityActivateModifierModel") == null) return error.UnknownWeaponBehavior;
            try out.put(a, &w, "behaviors", try out.without(a, w.get("behaviors"), "DamageUpPerAbilityActivateModifierModel"));
            try out.put(a, &w, "weaponBehaviors", try out.without(a, w.get("weaponBehaviors"), "DamageUpPerAbilityActivateModel"));
        }
        const spin = try raw.behavior("SpinModel");
        try out.extend(a, &w, .{ .weaponBehaviors = try out.without(a, w.get("weaponBehaviors"), "SpinModel"), .fireWithoutTarget = false });
        var item = try resolve.weapon(a, tower, attack, w);
        if (moab) {
            const rules = try out.field(&item, "targetFilter");
            if (!rules.exists()) rules.* = out.object();
            try out.put(a, rules, "moab", true);
        }
        try out.add(a, group, .{
            .weapon = item,
            .auto = source.get("fireWithoutTarget"),
            .unconditional = model.value("fireWithoutTarget"),
            .mode = target,
            .mainRotation = out.truth(source.get("salvo").get("mainRotation")),
            .spin = if (spin) |q| try q.number("rotationPerSecond") * @as(f32, 1.0 / 60.0) else 0,
        });
    }
    if (try it.next() != null) return error.MissingWeapon;
    return true;
}

fn grapple(c: *const Compiler, action: Record) !Node {
    return hookSpec(c, try action.only("attacks") orelse return .{});
}

pub fn hookSpec(c: *const Compiler, attack: Record) !Node {
    const a = c.a;
    const target = try attack.behavior("TargetGrapplableModel") orelse return .{};
    const w = try attack.only("weapons") orelse return .{};
    const shot = try w.require("projectile");
    const tow = try shot.behavior("MoabTakedownModel") orelse return .{};
    const travel = try shot.behavior("LinearTravelModel") orelse return .{};
    const filter = try attack.behavior("AttackFilterModel") orelse return .{};
    var it = try filter.children("filters");
    var excluded = out.array(a);
    var detect = true;
    while (try it.next()) |rule| {
        if (rule.is("FilterWithTagsModel") and rule.truth("inclusive")) {
            for (try rule.values("tags")) |tag| try out.add(a, &excluded, tag);
        } else if (rule.is("FilterInvisibleModel")) {
            detect = !rule.truth("isActive");
        } else if (rule.is("FilterOutTagModel")) {
            try out.add(a, &excluded, rule.value("tag"));
        } else return .{};
    }
    const mutation = try shot.behavior("AddBehaviorToBloonModel");
    const cash = if (mutation) |q| try q.behavior("GiveCashOnPopModel") else null;
    return out.node(a, .{
        .kind = "grapple",
        .hooks = target.value("hooks"),
        .zomg = target.value("zomgHooksRequired"),
        .bad = target.value("badHooksRequired"),
        .excluded = excluded,
        .detect = detect,
        .tow = tow.value("speed"),
        .speed = travel.value("speed"),
        .radius = tow.value("destroyBloonRadius"),
        .bonus = if (cash) |q| q.value("cashMultiplier") else zero,
    });
}

fn field(m: ?Record, key: Text) graph.Value {
    return if (m) |q| q.value(key) else zero;
}
fn drops(c: *const Compiler, action: Record) !Node {
    const a = c.a;
    var items = out.array(a);
    var attacks = try action.children("attacks");
    while (try attacks.next()) |attack| {
        if (!try appendDrops(c, attack, &items)) return .{};
    }
    if (!items.nonempty()) return .{};
    return out.node(a, .{ .kind = "drops", .items = items });
}

pub fn crateBurst(c: *const Compiler, attack: Record) !Node {
    const a = c.a;
    const weapon = try attack.only("weapons") orelse return .{};
    const filter = try weapon.behavior("EmissionsPerRoundFilterModel") orelse return .{};
    const salvo = try weapon.require("emission");
    if (try filter.int("count") != 1 or !salvo.is("EmissionOverTimeModel")) return error.UnsupportedDropSchedule;
    var items = out.array(a);
    if (!try appendDrops(c, attack, &items)) return error.UnsupportedDrop;
    return out.node(a, .{
        .drop = try items.at(0),
        .count = salvo.value("count"),
        .delay = try salvo.frames("initialFireDelay"),
        .gap = try salvo.frames("timeBetween"),
        .between = weapon.truth("fireBetweenRounds"),
    });
}

fn appendDrops(c: *const Compiler, attack: Record, items: *Node) !bool {
    const a = c.a;
    const random = try attack.behavior("RandomPositionBasicModel");
    var it = try attack.children("weapons");
    while (try it.next()) |w| {
        const plane = try w.require("projectile");
        const turn = try w.behavior("AngleToMapCenterModel");
        if (turn == null and random == null) return false;
        const trigger = try plane.behavior(if (turn != null) "CreateProjectileOnExpireModel" else "CreateProjectileOnExhaustFractionModel") orelse return false;
        const age = try plane.behavior("AgeModel") orelse return false;
        const travel = try plane.behavior("TravelStraitModel");
        const parcel = try trigger.require("projectile");
        const pickup = try parcel.behavior("PickupModel");
        const lives = try parcel.behavior("LivesModel");
        const reward = lives orelse try parcel.behavior("CashModel");
        const duration = try parcel.behavior("AgeModel") orelse return false;
        if (reward) |q| if (pickup == null or try q.number("minimum") != try q.number("maximum")) return false;
        const release = @as(f64, try age.number("lifespan")) * try trigger.fallback("durationfraction", .{ .int = 1 }).number() * 60;
        try out.add(a, items, .{
            .transport = .{
                .attack = attack.name(),
                .projectile = plane.name(),
                .duration = try frames(age, "lifespan"),
                .fraction = trigger.fallback("durationfraction", .{ .int = 1 }),
                .pierceFraction = trigger.fallback("fraction", .{ .int = 1 }),
                .rounds = age.value("rounds"),
                .parcelRounds = duration.value("rounds"),
                .radius = plane.value("radius"),
                .pierce = plane.value("pierce"),
                .parcel = parcel.name(),
                .parcelRadius = parcel.value("radius"),
                .parcelPierce = parcel.value("pierce"),
                .collidable = parcel.truth("canCollideWithBloons"),
            },
            .air = turn != null,
            .angle = field(turn, "offset"),
            .jitter = field(turn, "range"),
            .speed = field(travel, "speed"),
            .radius = .{ field(random, "minRadius"), field(random, "maxRadius") },
            .border = field(random, "mapBorder"),
            .release = @as(i32, @intFromFloat(@max(0, @as(f32, @floatCast(release))))),
            .amount = field(reward, "minimum"),
            .lives = lives != null,
            .pickup = .{
                .delay = if (pickup) |q| try frames(q, "delay") else 0,
                .duration = try frames(duration, "lifespan"),
                .collect = field(pickup, "collectRadius"),
                .salvage = field(reward, "salvage"),
            },
        });
    }
    return true;
}

pub fn attackEffect(c: *const Compiler, t: Record, b: Record) !Node {
    const a = c.a;
    const base = t.value("baseId");
    var group = out.array(a);
    if (b.is("MarkedToPopModel")) {
        for ([_]Text{ "markingAttackModel", "executionAttackModel" }) |key| {
            if (!try append(c, &group, try b.require(key), true)) return .{};
        }
        if ((try group.list()).len != 2) return .{};
        return out.node(a, .{
            .kind = "attack",
            .group = group,
            .once = false,
            .duration = 0,
            .processNow = false,
            .require = true,
            .replace = true,
            .roundEnd = false,
            .phases = .{ b.value("markingTimeFrames"), b.value("executionTimeMaxFrames") },
        });
    }
    if (base.is("Ezili")) {
        if (try b.only("attacks")) |attack| if (try attack.only("weapons")) |w| {
            const p = try w.require("projectile");
            if (try p.behavior("CreateTowerModel")) |spawn| {
                const unit = try spawn.require("tower");
                if (!unit.value("baseId").is("SacrificialTotem")) return .{};
                const expire = try unit.behavior("TowerExpireModel") orelse return .{};
                var traits = out.object();
                var behaviors = try unit.list();
                while (try behaviors.next()) |support| {
                    if (!std.mem.endsWith(u8, support.kind(), "SupportModel")) continue;
                    if (!try @import("buffs.zig").apply(c, unit, support, &traits)) return .{};
                }
                for (try out.rows(&traits, "buffs")) |*buff| {
                    try out.put(a, buff, "radius", unit.value("range"));
                    try out.put(a, buff, "own", true);
                }
                return out.node(a, .{
                    .kind = "totem",
                    .duration = try expire.frames("lifespan"),
                    .buffs = traits.get("buffs"),
                });
            }
        };
    }
    if (base.is("MonkeyBuccaneer")) {
        const hook = try grapple(c, b);
        if (hook.exists()) return hook;
    }
    if (base.is("SniperMonkey") or base.is("HeliPilot")) {
        const supplies = try drops(c, b);
        if (supplies.exists()) return supplies;
    }
    var it = try b.children("attacks");
    while (try it.next()) |model| if (!try append(c, &group, model, false)) return .{};
    if (!group.nonempty()) return .{};
    return out.node(a, .{
        .kind = "attack",
        .duration = try frames(b, "lifespan"),
        .group = group,
        .once = b.value("isOneShot"),
        .processNow = b.value("processOnActivate"),
        .require = b.value("cancelIfNoTargets"),
        .replace = b.value("turnOffExisting"),
        .roundEnd = b.value("endOnRoundEnd"),
    });
}

pub fn summon(c: *const Compiler, t: Record) !Node {
    var unit = try @import("air.zig").deploy(c, t);
    try out.put(c.a, &unit, "kind", "summon");
    return unit;
}
pub fn deploy(c: *const Compiler, search: Record, trigger: Record) !Node {
    const target = try search.require("towerModel");
    var it = try trigger.children("attacks");
    while (try it.next()) |attack| {
        var list = try attack.children("weapons");
        while (try list.next()) |w| {
            const p = try w.require("projectile");
            const create = try p.behavior("CreateTowerModel") orelse continue;
            if (!create.truth("positionAtTarget")) continue;
            const t = try create.require("tower");
            if (!t.value("baseId").is(try target.text("baseId"))) continue;
            const age = try p.behavior("AgeModel") orelse return error.MissingAge;
            var unit = try summon(c, t);
            try out.extend(c.a, &unit, .{ .delay = try age.frames("lifespan"), .landing = .{
                .search = search.value("searchRadius"),
                .spacing = search.value("pointDistance"),
                .radius = t.value("radius"),
                .category = t.value("towerSet"),
                .name = t.value("baseId"),
            } });
            return unit;
        }
    }
    return .{};
}

pub fn sequence(c: *const Compiler, action: Record) !Node {
    const attack = try action.only("attacks") orelse return .{};
    const weapon = try attack.only("weapons") orelse return .{};
    const cursor = try weapon.behavior("CreateSequencedTypedTowerCurrentIndexModel") orelse return .{};
    const p = try weapon.require("projectile");
    const arrival = try p.behavior("ArriveAtTargetModel") orelse return .{};
    const age = try p.behavior("AgeModel") orelse return .{};
    if (!cursor.truth("onlyAllowOneTowerPerType") or try p.behavior("CreateTowersInSequenceModel") == null) return .{};
    var choices = out.array(c.a);
    var it = try cursor.children("towers");
    while (try it.next()) |t| {
        const trigger = try t.behavior("CreateProjectileOnTowerDestroyModel") orelse return .{};
        const e = try trigger.require("emissionModel");
        if (!e.is("SingleEmissionModel")) return .{};
        var explosion = try c.projectile(try trigger.require("projectileModel"), 0);
        try out.put(c.a, &explosion, "emission", e.kind());
        var unit = try @import("air.zig").deploy(c, t);
        const shape = try t.require("footprint");
        try out.extend(c.a, &unit, .{ .landing = .{ .search = 1, .spacing = 1, .radius = shape.value("radius"), .category = t.value("towerSet"), .name = t.value("baseId"), .blocks = !shape.truth("doesntBlockTowerPlacement") }, .explosion = try @import("projectile.zig").resolve(c.a, explosion, 0) });
        try out.add(c.a, &choices, unit);
    }
    return out.node(c.a, .{ .kind = "sequence", .speed = arrival.value("altSpeed"), .offset = attack.value("offsetX"), .age = try age.frames("lifespan"), .towers = choices });
}
