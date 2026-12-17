//! Read the installed boss behaviors and preserve action-specific layer
//! dependencies. Boss spawns do not count toward a parent's leak damage.
const std = @import("std");
const graph = @import("../assets/graph.zig");
const out = @import("../assets/output.zig");
const spec = @import("spec.zig");
const Allocator = std.mem.Allocator;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;

fn required(b: Record, name: Text) !Record {
    return try b.behavior(name) orelse error.MissingBossBehavior;
}
fn named(b: Record, kind: Text, action: Text) !Record {
    var it = try b.list();
    while (try it.next()) |q| if (q.is(kind) and q.value("actionId").is(action)) return q;
    return error.MissingBossAction;
}
fn timer(b: Record, action: Text) !i32 {
    var it = try b.list();
    while (try it.next()) |q| {
        if (q.is("TimeTriggerModel") and try q.contains("actionIds", action)) return q.frames("interval");
    }
    return error.MissingBossTimer;
}

fn family(b: Record) !spec.Family {
    const name = b.name();
    if (std.mem.startsWith(u8, name, "DreadRockBloon")) return .DreadRockBloon;
    if (b.truth("isBossSegment")) {
        inline for (.{ spec.Family.DiamondbackHead, spec.Family.DiamondbackMiddle, spec.Family.DiamondbackTail }) |kind|
            if (std.mem.startsWith(u8, name, @tagName(kind))) return kind;
        return error.UnknownBossSegment;
    }
    return std.meta.stringToEnum(spec.Family, try b.text("baseId")) orelse error.UnknownBoss;
}

fn spawnEvent(action: Text) !spec.Event {
    if (std.mem.startsWith(u8, action, "SpawnLychSoul")) return .skull;
    const names = .{ "StrongSpawn", "StrongSecondSpawn", "WeakSpawn", "Skull", "WeakerSpawn", "SmallSpawn", "LargeSpawn", "HeadBloonSpit", "BodyBloonSpit", "RegularSpawn", "RushSpawn", "SpawnUndeadMoabs" };
    const events = [_]spec.Event{ .skull, .skull, .skull, .skull, .bleed, .small, .large, .head, .body, .regular, .rush, .soul };
    inline for (names, events) |key, event| if (std.mem.eql(u8, key, action)) return event;
    return error.UnknownBossSpawn;
}

fn spawn(a: Allocator, q: Record) !Node {
    var layers = out.array(a);
    if (q.has("bloonTypePerTombstoneTier")) {
        for (try q.values("bloonTypePerTombstoneTier")) |v| try out.add(a, &layers, v);
    } else try out.add(a, &layers, q.value("bloonType"));
    const animated = (try q.values("animCurveIds")).len != 0 or (try q.values("moabAnimCurveIds")).len != 0;
    return out.node(a, .{
        .event = try spawnEvent(try q.text("actionId")),
        .layers = layers,
        .count = q.value("spawnCount"),
        .interval = q.value("spawnOverTime"),
        .ahead = q.value("spawnDistAhead"),
        .min = q.value("spawnTrackMin"),
        .max = q.value("spawnTrackMax"),
        .animation = if (animated) try q.frames("animationLength") else 0,
        .protected = q.truth("invulnerableWhileAnimating"),
    });
}

fn shell(a: Allocator, b: Record) !Node {
    const armour = try required(b, "GenerateArmourActionModel");
    const shield = try required(b, "ApplyTowerSetImmunityModel");
    const rocks = try required(b, "SpawnBloonsUntilArmourBreaksActionModel");
    var immunities = out.array(a);
    for (try shield.values("immunities")) |v| try out.add(a, &immunities, (try v.pair())[1]);
    return out.node(a, .{
        .amount = armour.value("amount"),
        .speed = armour.value("speedMultiplier"),
        .reduction = (try required(b, "DamageReductionModel")).value("amount"),
        .tags = try armour.values("tags"),
        .properties = armour.value("properties"),
        .immunities = immunities,
        .rocks = rocks.value("bloonType"),
        .interval = try rocks.frames("timeBetweenSpawns"),
        .initial = rocks.value("initialSpawnPackSize"),
        .on_spawn = rocks.value("performActionOnSpawn"),
        .inherit = rocks.value("inheritImmunityFromParent"),
    });
}

fn storm(a: Allocator, b: Record) !Node {
    const stun = try required(b, "StunTowersInRadiusActionModel");
    const knock = try named(b, "SetSpeedPercentActionModel", "KnockBack");
    const pulse = try required(b, "DestroyProjectilesInRadiusActionModel");
    const reflect = try required(b, "ReflectProjectilesInRadiusActionModel");
    const speed = try required(b, "BuffBloonSpeedModel");
    return out.node(a, .{
        .stun_radius = stun.value("radius"),
        .stun = try stun.frames("stunDuration"),
        .paragon_scale = stun.value("paragonStunTimeMultiplier"),
        .lock_sale = stun.value("blockTowerSelling"),
        .knockback = knock.value("distance"),
        .movement = try knock.frames("time"),
        .shield = try (try named(b, "WaitForSecondsActionModel", "InvulnerabilityDuration")).frames("delayTime"),
        .pulse = try timer(b, "DestroyProjectiles"),
        .radius = pulse.value("radius"),
        .ignore_powers = pulse.value("ignorePowerProjectiles"),
        .reflect = try reflect.frames("lifespan"),
        .inner = reflect.value("innerRadius"),
        .outer = reflect.value("outerRadius"),
        .damping = reflect.value("reflectionDamper"),
        .speed = speed.value("speedBoost"),
        .debuff = speed.value("debuffInRadius"),
    });
}

fn portal(a: Allocator, b: Record) !Node {
    const dash = try required(b, "DashForwardsActionModel");
    const phase = try required(b, "PhayzeBehaviorModel");
    const projectile = try required(b, "ThrowBloonsActionModel");
    return out.node(a, .{
        .shield = (try required(b, "GenerateShieldActionModel")).value("amount"),
        .shield_speed = phase.value("shieldSpeedBoost"),
        .speeds = try phase.values("powerLevels"),
        .dash = dash.value("speedMultiplier"),
        .distance = dash.value("dashDistance"),
        .delay = try (try named(b, "WaitForSecondsActionModel", "SkullDelay")).frames("delayTime"),
        .interval = try timer(b, "TimerEffectsOff"),
        .restore = try (try named(b, "WaitForSecondsActionModel", "RestoreTimerEffects")).frames("delayTime"),
        .throw_interval = try timer(b, "ThrowBloonsAction"),
        .throw_min = projectile.value("offsetMin"),
        .throw_max = projectile.value("offsetMax"),
        .throw_speed = projectile.value("speedMultiplier"),
        .add_camo = projectile.value("addCamo"),
    });
}

fn fire(a: Allocator, b: Record) !Node {
    const heat = try required(b, "OverheatTriggerModel");
    const rock = try required(b, "CreatePropsOnBloonActionModel");
    const ball = try required(b, "FireballActionModel");
    return out.node(a, .{
        .limit = heat.value("maxHeatLevel"),
        .heat_delay = try heat.frames("heatEffectCooldown"),
        .effect = try heat.frames("heatEffectDuration"),
        .immune = heat.value("immuneHeat"),
        .hit = heat.value("damagedHeat"),
        .idle_time = try heat.frames("heatIdleDelay"),
        .ability_added = heat.value("abilityCooldownAddition"),
        .passive = heat.value("passiveHeatReduction"),
        .idle = heat.value("idleHeatReduction"),
        .ice = heat.value("iceHeatReduction"),
        .burn = try heat.frames("projectileBurnLifespan"),
        .decay = heat.value("heatDecayStrength"),
        .stun = try heat.frames("stunDuration"),
        .ability_heat = heat.value("abilityCooldownHeatModifier"),
        .exceptions = try heat.values("abilityTowerFilter"),
        .full = heat.value("fillHeatOnSpawn"),
        .add = (try required(b, "AddHeatActionModel")).value("heatPercent"),
        .range = (try required(b, "RangeReductionZoneModel")).value("rangeMultiplier"),
        .cooldown = (try required(b, "AbilityCooldownZoneModel")).value("multiplier"),
        .clear = try timer(b, "RemoveDot"),
        .rock_delay = try (try named(b, "WaitForSecondsActionModel", "RockTimer")).frames("delayTime"),
        .rock_radius = rock.value("rockCircleRadius"),
        .rock_count = rock.value("rockAmount"),
        .rock_time = try rock.frames("rockDuration"),
        .projectile_speed = ball.value("projectileSpeed"),
        .projectile_stun = try ball.frames("stunDuration"),
        .pool_time = try ball.frames("magmaPoolDuration"),
        .pool_radius = ball.value("magmaPoolRadius"),
        .rate = ball.value("rateMultiplier"),
        .pool_range = ball.value("rangeMultiplier"),
        .targeting = try ball.values("fireballTargetting"),
        .heat_levels = try ball.values("heatPercents"),
    });
}

fn clock(q: Record, comptime prefix: Text) !spec.Lych.Clock {
    return .{
        .interval = @intCast(try q.frames(prefix ++ "Interval")),
        .initial = @intCast(try q.frames(prefix ++ "InitialInterval")),
        .exit = @intCast(try q.frames(prefix ++ "EtherealExitInterval")),
    };
}

fn lych(a: Allocator, b: Record) !Node {
    const main = try required(b, "LychBossSuperScriptModel");
    const tombstone = try required(b, "LychTombstoneSpawnActionModel");
    const drain = try required(b, "AbsorbTowerBuffsActionModel");
    const heal = try required(b, "HealSelfActionModel");
    return out.node(a, .{
        .drain = try clock(main, "drain"),
        .regrow = try clock(main, "regrow"),
        .grave = try clock(main, "tombstone"),
        .after_drain = try main.frames("regrowDrainInterval"),
        .tombstone = tombstone.value("bloonType"),
        .grave_hp = main.value("tombstoneHealthOverride"),
        .moab_hp = main.value("tombstoneMoabHealthOverride"),
        .bfb_hp = main.value("tombstoneBfbHealthOverride"),
        .zomg_hp = main.value("tombstoneZomgHealthOverride"),
        .grave_speed = main.value("tombstoneSpawnSpeedModifier"),
        .grave_offset = tombstone.value("spawnDistAhead"),
        .ghost_speed = (try named(b, "SetSpeedPercentActionModel", "SpeedDown")).value("percent"),
        .radius = drain.value("radius"),
        .stun = try drain.frames("towerFreezeDuration"),
        .ignored = try drain.values("ignoredBuffs"),
        .always = try drain.values("buffsAlwaysRemoved"),
        .no_heal = try drain.values("buffsThatDontHeal"),
        .destroyed = try drain.values("towersWhichAreDestroyed"),
        .heal = heal.value("healPercent"),
        .increase = heal.value("bossSkullIncreasePercent"),
        .worth = (try required(b, "WorthReductionModel")).value("worthMultiplier"),
    });
}

fn serpent(a: Allocator, b: Record) !Node {
    const q = try required(b, "DiamondbackBehaviorModel");
    return out.node(a, .{
        .head = q.value("headSegmentBloonId"),
        .body = q.value("middleSegmentBloonId"),
        .tail = q.value("tailSegmentBloonId"),
        .segments = q.value("numOfMiddleSegments"),
        .spacing = q.value("segmentSpacing"),
        .head_spacing = q.value("extraHeadSpacing"),
        .tail_spacing = q.value("extraTailSpacing"),
        .regenerate = try q.frames("tailShieldRegenerateTime"),
        .pause = try q.frames("skullInvulnerableTime"),
        .bleed = q.value("bloonBleedHealthPercent"),
        .shield = q.value("tailShieldMaxHealthPercent"),
        .multiplier = q.value("tailDamageMultiplier"),
        .intro = q.value("playIntro"),
    });
}

pub fn describe(a: Allocator, b: Record) !Node {
    const kind = try family(b);
    const name = b.name();
    const tier = std.fmt.charToDigit(name[name.len - 1], 10) catch 0;
    var spawns = out.array(a);
    var result = try out.node(a, .{ .kind = kind, .tier = tier, .elite = std.mem.indexOf(u8, name, "Elite") != null });
    var it = try b.list();
    while (try it.next()) |q| {
        if (q.is("HealthPercentTriggerModel") or q.is("LychBossSuperScriptModel")) {
            const values = try q.values(if (q.is("HealthPercentTriggerModel")) "percentageValues" else "etherealHealthPercentageValues");
            if (q.truth("repeatFirst")) {
                if (values.len != 1) return error.InvalidBossThreshold;
                try out.put(a, &result, "repeat", values[0]);
            } else try out.extend(a, &result, .{ .skulls = values, .prevent = q.value("preventFallthrough") });
        } else if (q.is("SpawnDeathAnimModel")) {
            if (q.value("spawnAnimTrigLabel").truth()) try out.put(a, &result, "intro", try q.frames("spawnAnimLength"));
            if (q.value("deathAnimTrigLabel").truth()) try out.put(a, &result, "death", try q.frames("deathAnimLength"));
        } else if (q.is("SpawnBloonsActionModel") or q.is("SpawnTombstoneBloonsActionModel")) {
            try out.add(a, &spawns, try spawn(a, q));
        } else if (q.is("CapReceivedDamageModel")) {
            try out.put(a, &result, "cap", q.value("cap"));
        } else if (q.is("IncreasePierceConsumptionModel")) {
            try out.put(a, &result, "pierce", q.value("addition"));
        }
    }
    const behavior = switch (kind) {
        .Bloonarius, .DreadRockBloon, .DiamondbackHead, .DiamondbackMiddle, .DiamondbackTail, .DiamondBloon => Node{},
        .Dreadbloon => try shell(a, b),
        .Vortex => try storm(a, b),
        .Phayze => try portal(a, b),
        .Blastapopoulos => try fire(a, b),
        .Lych => try lych(a, b),
        .Diamondback => try serpent(a, b),
        .MiniLych => try out.node(a, try timer(b, "SpawnUndeadMoabs")),
        .Tombstone => blk: {
            const grave = try required(b, "TombstoneSpawnerModel");
            break :blk try out.node(a, .{
                .initial = try grave.frames("spawnInitialInterval"),
                .interval = try grave.frames("spawnInterval"),
                .rush = grave.value("rushTier"),
                .destroy = try (try required(b, "DestroySelfActionModel")).frames("destroyDelay"),
            });
        },
    };
    try out.extend(a, &result, .{ .behavior = behavior, .spawns = spawns });
    return result;
}
