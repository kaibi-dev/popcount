//! Allocate an index before descending into a projectile tree. The same
//! export node can occur as both a gate and a weapon, or be shared by a
//! critical-hit variant. Retain indices across array growth, never pointers.
const std = @import("std");
const json = @import("json.zig");
const Text = json.Text;
const Node = json.Node;
const Allocator = std.mem.Allocator;
const graph = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");
const status = @import("../catalog/types/status.zig");
const timing = @import("../catalog/types/timing.zig");
const terrain = @import("terrain.zig");
const travel = @import("travel.zig");
const fx = @import("effects.zig");
const none = model.none;
const Attack = model.Attack;
const Role = enum { weapon, payload };

fn identity(r: Node) !usize {
    if (r.v != .object or r.v.object.count() == 0) return error.EmptyModel;
    return @intFromPtr(r.v.object.keys().ptr);
}

pub const Builder = struct {
    a: Allocator,
    layers: *@import("layers.zig").Table,
    shop: *const @import("shop.zig").Index,
    scene: terrain.Scene,
    attacks: std.ArrayList(Attack) = .empty,
    effects: std.ArrayList(status.Spec) = .empty,
    saved: std.AutoHashMapUnmanaged(usize, u32) = .empty,
    mutations: std.AutoHashMapUnmanaged(usize, u32) = .empty,
    depth: u32 = 0,

    fn slot(b: *Builder) !u32 {
        if (b.attacks.items.len >= 250000) return error.TooManyAttacks;
        const id: u32 = @intCast(b.attacks.items.len);
        try b.attacks.append(b.a, undefined);
        return id;
    }
    pub fn periodic(b: *Builder, damage: u32, immune: u32, distribute: bool, modifiers: []const model.Modifier) !u32 {
        const id = try b.slot();
        b.attacks.items[id] = .{ .step = 0, .lifetime = 1, .damage = damage, .pierce = 1, .radius = 0, .period = 1, .reach = 0, .camo = true, .sees_camo = true, .immune = immune, .distribute = distribute, .modifiers = modifiers };
        return id;
    }
    pub fn effect(b: *Builder, r: Node) anyerror!u32 {
        const key = try identity(r);
        if (b.mutations.get(key)) |id| return id;
        const id: u32 = @intCast(b.effects.items.len);
        try b.mutations.put(b.a, key, id);
        try b.effects.append(b.a, undefined);
        const spec = try fx.mutation(b, r);
        b.effects.items[id] = spec;
        return id;
    }
    pub fn register(b: *Builder, r: Node, role: Role) anyerror!u32 {
        if (!r.exists()) return none;
        const key = try identity(r);
        if (b.saved.get(key)) |id| return id;
        const id = try b.slot();
        try b.saved.put(b.a, key, id);
        try b.fill(id, r, role, false);
        return id;
    }
    pub fn variant(b: *Builder, r: Node, role: Role) anyerror!u32 {
        if (!r.exists()) return error.MissingVariant;
        const id = try b.slot();
        try b.fill(id, r, role, true);
        return id;
    }

    pub fn weapons(b: *Builder, r: Node) ![]const graph.Weapon {
        if (try r.flag("unarmed")) return &.{};
        const extra = try r.items("additional");
        if (extra.len > 128) return error.TooManyWeapons;
        const list = try b.a.alloc(graph.Weapon, 1 + extra.len);
        for (list, 0..) |*w, i| {
            const part = if (i == 0) r else extra[i - 1];
            var gate = Node{};
            if (part.get("gatedBy").exists()) {
                const key = try part.str("gatedBy");
                if (r.get("attackName").is(key)) gate = r else for (extra) |other| {
                    if (other.get("attackName").is(key)) {
                        gate = other;
                        break;
                    }
                }
            }
            const id = try b.register(part, .weapon);
            const target = try part.read(?model.Target, "priority");
            const custom = try part.value(u32, "customStartCooldownFrames", 0);
            w.* = .{ .attack = id, .gate = try b.register(gate, .weapon), .priority = if (b.attacks.items[id].airborne) target else try part.read(?model.Target, "fixedTarget"), .starting = if (!try part.flag("startInCooldown")) 0 else if (custom != 0) custom else b.attacks.items[id].period };
        }
        return list;
    }
    pub fn deployment(b: *Builder, r: Node) !@import("../catalog/types/deployments.zig").Deployment.Layout {
        const rule = terrain.SiteRule{ .name = "", .radius = try r.read(f32, "radius"), .category = try r.read(u32, "category"), .types = &.{ try r.value(Text, "area", "land"), "shallowWater" } };
        return r.record(b.a, @import("../catalog/types/deployments.zig").Deployment.Layout, .{ .surfaces = try b.scene.surfaces(b.a, &.{rule}) });
    }

    fn fill(b: *Builder, id: u32, r: Node, role: Role, is_variant: bool) anyerror!void {
        if (b.depth >= 12) return error.ProjectileTreeTooDeep;
        b.depth += 1;
        defer b.depth -= 1;
        var slots = model.AttackBehavior.Builder{};
        var x = try base(b.a, r, role, &slots);
        if (r.has("knockSpeed")) {
            slots.knock_speed = try r.read(f32, "knockSpeed");
            if (!(slots.knock_speed > 0)) return error.InvalidKnockback;
            slots.knock_exclude = try b.layers.tag("Bfb") | try b.layers.tag("Zomg") | try b.layers.tag("Ddt");
            x.distribute = true;
            x.override_distribution = true;
        }
        const triggers = try r.items("triggers");
        const actions = try b.a.alloc(model.Trigger, triggers.len);
        for (triggers, actions) |row, *action| {
            action.* = try b.trigger(row);
            // Projectile.get_ExhaustDurationFraction (fb4990) reads the
            // Age behavior. TravelStrait's own lifetime cannot advance it.
            if (action.kind == .exhaust_fraction and action.duration_fraction > 0 and
                !r.get("ageFrames").exists() and !try r.get("behaviors").hasString("AgeModel"))
                action.duration_fraction = -1;
        }
        x.triggers = actions;
        if (r.has("gateMana")) {
            slots.magus = try r.read(@import("../catalog/types/weapons.zig").Magus.Gate, "gateMana");
            slots.mana_change = try r.read(i32, "manaChange");
        }
        const zombie = r.get("zombie");
        if (zombie.exists()) slots.zombie = .{ .cost = try zombie.read(u32, "cost"), .shot = try b.register(zombie.get("shot"), .payload) };
        slots.sky = try b.sky(r);
        if (r.has("emitters")) slots.emitters = try b.shop.mask(r.get("emitters"));
        if (r.get("frostTracking").exists()) slots.frost_tracking = try r.get("frostTracking").decode(b.a, @import("../catalog/types/weapons.zig").Frost.Tracking);
        if (r.get("rime").exists()) {
            const q = r.get("rime");
            slots.rime = .{
                .slow = try b.effect(try q.need("slow")),
                .freeze = try b.effect(try q.need("freeze")),
                .burst = try b.register(try q.need("burst"), .payload),
            };
        }
        // BloonPropertyHelper..cctor (517416). The rime modifier tests
        // the original Shatter, Glacier, Cold and Frigid damage types.
        slots.cold = switch (try r.value(u32, "originalImmune", x.immune)) {
            1, 4, 5, 12 => true,
            else => false,
        };
        if (r.get("psi").exists()) {
            const spec = r.get("psi");
            const kill = try b.periodic(1, 0, true, &.{});
            b.attacks.items[kill].override_distribution = true;
            slots.psi = try spec.record(b.a, @import("../catalog/types/heroes.zig").Psi.Spec, .{
                .super = try b.layers.tag("Super"),
                .kill = kill,
                .resonance = try b.register(spec.get("resonance"), .payload),
            });
            const tags = try r.items("preference");
            const order = try b.a.alloc(u64, tags.len);
            for (order, tags) |*value, tag| value.* = try b.layers.tag(try tag.string());
            slots.preference = order;
        }
        try @import("impact.zig").apply(b, r, &slots);
        slots.rules = try b.rules(r, role, is_variant);
        const line = r.get("line");
        if (line.exists()) slots.line = try line.record(b.a, @import("../catalog/types/projectiles.zig").Beam.Line, .{
            .to_target = try line.flag("toTarget"),
            .tower_rotation = try line.flag("towerRotation"),
            .from_target = try line.read(f32, "length"),
            .first = try b.register(line.get("first"), .payload),
            .end = try b.register(line.get("end"), .payload),
        });
        const raw = try r.items("mutations");
        const ids = try b.a.alloc(u32, raw.len);
        for (raw, ids) |q, *v| v.* = try b.effect(q);
        x.effects = ids;
        const buff = r.get("heatBuff");
        if (buff.exists()) {
            var tags: std.ArrayList(model.Modifier) = .empty;
            if (buff.get("tag").exists()) try tags.append(b.a, try fx.modifier(b.layers, buff.get("tag")));
            slots.heat_buff = try buff.record(b.a, @import("../catalog/types/abilities.zig").Heat.Buff, .{ .tags = tags.items });
        }
        const bonus = r.get("bonusProjectile");
        if (bonus.exists()) slots.bonus_projectile = try bonus.record(b.a, @import("../catalog/types/abilities.zig").Heat.Bonus, .{ .attack = try b.register(bonus.get("shot"), .weapon) });
        slots.other = try b.register(r.get("other"), .weapon);
        if (r.get("duplicates").exists()) slots.duplicates = try r.get("duplicates").decode(b.a, @import("../catalog/types/aircraft.zig").Jet.Duplicate);
        slots.paired = try b.register(r.get("paired"), .weapon);
        const alternates = try r.items("alternates");
        if (alternates.len > 0) {
            const items = try b.a.alloc(@import("../catalog/types/timing.zig").Alternate, alternates.len);
            for (items, alternates) |*item, alt| item.* = try alt.record(b.a, @TypeOf(item.*), .{ .attack = try b.register(alt.get("shot"), .weapon) });
            slots.alternates = items;
        }
        slots.alternate = try b.register(r.get("alternate"), .weapon);
        if (slots.alternate != none) slots.swap_every = try r.read(u32, "swapEvery");
        x.modifiers = try fx.modifiers(b.layers, r.get("modifiers"));
        x.filter = try fx.condition(b.layers, r.get("targetFilter"));
        x.collision = try fx.condition(b.layers, r.get("collisionFilter"));
        const carry = r.get("carry");
        if (carry.exists()) slots.carry = try carry.record(b.a, model.Carry, .{
            .targets = try b.layers.mask(carry.get("targets")),
            .colliders = try b.layers.mask(carry.get("colliders")),
            .reverse = try r.get("rail").flag("reverse"),
        });
        slots.force_carry = try b.layers.mask(r.get("forceCarry"));
        if (r.get("morph").exists()) slots.morph = try b.layers.index(try r.str("morph"));
        const mix = r.get("mixture");
        if (mix.exists()) slots.mixture = try mix.record(b.a, @import("../catalog/types/mixture.zig").Recipe, .{
            .exclude = try b.shop.mask(mix.get("exclude")),
            .modifiers = try fx.modifiers(b.layers, mix.get("modifiers")),
        });
        const shark = r.get("shark");
        if (shark.exists()) slots.shark = try shark.record(b.a, @import("../catalog/types/companions.zig").Shark.Rules, .{ .thrash = try b.register(shark.get("thrash"), .payload) });
        if (r.get("deployment").exists()) slots.deployment = try b.deployment(r.get("deployment"));
        const carrier = r.get("carrier");
        if (carrier.exists()) {
            const unit = try @import("units.zig").squadron(b, carrier);
            slots.carrier = .{
                .name = try b.a.dupe(u8, try carrier.str("name")),
                .height = try carrier.read(f32, "height"),
                .count = unit.count,
                .range = try carrier.read(f32, "range"),
                .reset = unit.reset,
                .sync_priority = try r.flag("syncPriority"),
                .mode = unit.mode,
                .weapons = unit.weapons,
                .speed = unit.aircraft.speed,
                .turn = unit.aircraft.turn,
                .fighter = unit.aircraft.fighter orelse return error.InvalidAircraft,
            };
        }
        const sentry = r.get("sentry");
        if (sentry.exists()) {
            slots.deployment = try b.deployment(sentry);
            const options = try sentry.items("options");
            if (options.len != 1 and options.len != 4) return error.InvalidSentry;
            const designs = try b.a.alloc(@import("../catalog/types/deployments.zig").Sentry.Design, options.len);
            for (options, designs) |q, *d| d.* = .{ .inherit_rotation = try q.flag("inheritRotation"), .position_at_target = try q.value(bool, "positionAtTarget", false), .height = try q.value(f32, "height", 0), .name = if (q.has("name")) try b.a.dupe(u8, try q.str("name")) else "", .attack = try b.register(q.get("attack"), .weapon), .lifespan = try q.read(u32, "lifespan"), .expiry = try b.register(q.get("expiry"), .payload) };
            slots.sentries = designs;
        }
        x.setBehaviors(try model.AttackBehavior.build(&slots, b.a));
        b.attacks.items[id] = x;
    }

    fn trigger(b: *Builder, r: Node) anyerror!model.Trigger {
        const kind = try r.str("kind");
        const names = [_]Text{ "CreateProjectileOnContactModel", "EmitOnDamageModel", "CreateProjectileOnExhaustPierceModel", "CreateProjectileOnExhaustFractionModel", "CreateDistanceProjectileOnExhaustFractionModel", "CreateProjectileOnExpireModel", "CreateProjectileOnBlockerCollideModel", "CreateProjectileOnIntervalModel", "ScaleProjectileOverTimeModel", "CreateProjectilesOnTrackOnExpireModel", "DestroyWhenCollidingWithModel", "CreateProjectilesOnTrackOnExhaustFractionModel" };
        const values = [_]@FieldType(model.Trigger, "kind"){ .contact, .damage, .exhaust_pierce, .exhaust_fraction, .exhaust_fraction, .expire, .blocker, .interval, .grow, .scatter, .cluster, .scatter_exhaust };
        const code = for (names, values) |key, v| {
            if (json.eq(kind, key)) break v;
        } else return error.UnknownProjectileTrigger;
        const shot = try r.need("shot");
        return .{
            .kind = code,
            .rail_split = try r.get("splitRail").decode(b.a, ?@import("../catalog/types/weapons.zig").Magus.Split),
            .minimum = try r.value(u32, "minimum", 0),
            .child = try b.register(shot, .payload),
            .at_bloon = try r.flag("atBloon"),
            .pass_hits = try r.flag("passHits"),
            .every = try r.read(u32, "every"),
            .count = try r.read(u32, "count"),
            .cooldown = try r.read(u32, "cooldown"),
            .rotation = try r.flag("useRotation"),
            .direct_contact = try r.flag("directContact"),
            .pierce_fraction = try r.value(f32, "fraction", 1),
            .duration_fraction = try r.value(f32, "duration", -1),
            .target_position = try r.flag("useTargetPosition"),
            .track_range = try r.value(f32, "trackRange", 0),
            .search_range = try r.value(f32, "searchRange", 0),
            .scatter_radius = try r.value(f32, "scatterRadius", 0),
            .collide_target = try r.flag("collideTarget"),
            .destroy = try r.flag("destroy"),
            .growth = if (json.eq(kind, names[4])) .{ try r.read(f32, "distance"), try r.read(f32, "perInterval"), try r.read(f32, "radiusChange") } else null,
        };
    }

    fn sky(b: *Builder, r: Node) anyerror![]const @import("../catalog/types/sky.zig").Rule {
        const Rule = @import("../catalog/types/sky.zig").Rule;
        const rows = try r.items("sky");
        const rules_out = try b.a.alloc(Rule, rows.len);
        for (rows, rules_out) |q, *v| {
            const tags = try b.layers.mask(q.get("tags"));
            v.* = switch (try q.read(std.meta.Tag(Rule), "kind")) {
                .wind => .{ .wind = try q.record(b.a, @FieldType(Rule, "wind"), .{ .arrow = try b.register(q.get("arrow"), .payload), .vacuum = try b.register(q.get("vacuum"), .payload) }) },
                .chill => blk: {
                    var chill = try q.record(b.a, @FieldType(Rule, "chill"), .{ .shard = try b.register(q.get("shard"), .payload), .slows = null });
                    // Chilled.Initialise (fc0ca0) constructs four SlowMutators.
                    // They participate in the same ordering as FreezeModel.
                    var ids: [4]u32 = undefined;
                    for (&ids, [_]f32{ chill.multiplier, chill.radius_multiplier, chill.first, chill.second }, 0..) |*id, speed, i| {
                        id.* = @intCast(b.effects.items.len);
                        try b.effects.append(b.a, .{
                            .kind = .ChilledModel,
                            .name = if (i % 2 == 0) "ChilledSlow" else "ChilledRadiusSlow",
                            .no_refresh = true,
                            .layers = 0,
                            .frames = chill.slow,
                            .after = false,
                            .glue = 0,
                            .speed = speed,
                            .moabs = chill.moab,
                            .block_growth = false,
                            .adjustments = &.{},
                            .filter = .{},
                            .on_damage = false,
                            .dont_copy = false,
                            .knockback = null,
                            .maim = &.{},
                            .bonus = 0,
                            .strip = 0,
                            .tag = 0,
                            .chance = 0,
                            .retain = false,
                            .stun = false,
                            .mark = 0,
                        });
                    }
                    chill.slows = ids;
                    break :blk .{ .chill = chill };
                },
                .charge => .{ .charge = try q.record(b.a, @FieldType(Rule, "charge"), .{ .bolt = try b.register(q.get("bolt"), .payload) }) },
                .rod => blk: {
                    var projectile: u32 = none;
                    if (q.get("projectileName").exists()) {
                        projectile = try b.periodic(0, 0, false, &.{});
                        const rod = &b.attacks.items[projectile];
                        rod.projectile_name = try b.a.dupe(u8, try q.str("projectileName"));
                        rod.pierce = @max(1, try q.read(f32, "pierce"));
                        rod.lifetime = try q.read(u32, "lifespan");
                        rod.collidable = false;
                        rod.owner_required = true;
                    }
                    break :blk .{ .rod = try q.record(b.a, @FieldType(Rule, "rod"), .{ .projectile = projectile, .bolt = try b.register(q.get("bolt"), .payload) }) };
                },
                .override => .{ .override = try q.record(b.a, @FieldType(Rule, "override"), .{ .tags = tags }) },
                .remains => .{ .remains = try q.record(b.a, @FieldType(Rule, "remains"), .{ .tags = tags, .patch = try b.register(q.get("patch"), .payload) }) },
                .explode => .{ .explode = try q.record(b.a, @FieldType(Rule, "explode"), .{ .explosion = try b.register(q.get("explosion"), .payload) }) },
            };
        }
        return rules_out;
    }

    fn rules(b: *Builder, r: Node, role: Role, is_variant: bool) anyerror!?timing.Rules {
        const row = r.get("weaponRules");
        if (!row.exists()) return null;
        var out = timing.Rules{};
        try row.assign(b.a, &out, .{ .minimum = "minRate", .life_rate = "lifeRate", .life_pierce = "lifePierce", .crit_roll = "critRoll", .empty_clip = "emptyClip" });
        const crit = row.get("critical");
        if (crit.exists() and !is_variant) {
            const id = try b.variant(r, role);
            b.attacks.items[id].damage = try (try crit.at(2)).number(u32);
            b.attacks.items[id].distribute = try (try crit.at(3)).scalar(bool);
            out.critical = .{ .lower = try (try crit.at(0)).number(u32), .upper = try (try crit.at(1)).number(u32), .payload = id };
        }
        const input = try row.items("rateFactors");
        const factors = try b.a.alloc(timing.Factor, input.len);
        for (input, factors) |q, *v| {
            const kind = try (try q.at(0)).scalar(@FieldType(timing.Factor, "kind"));
            const len: usize = switch (kind) {
                .leak => 1,
                .zone => 4,
                .distance, .standoff => 2,
            };
            const parts = try q.list();
            if (parts.len != 1 + len) return error.InvalidFactor;
            v.* = .{ .kind = kind, .values = @splat(0) };
            for (parts[1..], 0..) |part, i| v.values[i] = try part.number(f32);
        }
        out.factors = factors;
        const heat = row.get("heat");
        if (heat.exists()) out.heat = try heat.record(b.a, timing.Heat, .{ .burn = try b.effect(heat.get("burn")), .area = try b.register(heat.get("area"), .payload) });
        if (out.critical == null and out.heat == null and out.minimum == 0 and out.factors.len == 0 and out.crit_roll == null and !out.empty_clip and out.life_rate == null and out.life_pierce == null) return null;
        return out;
    }
};

fn base(a: Allocator, r: Node, role: Role, slots: *model.AttackBehavior.Builder) !Attack {
    const rate: f32 = if (role == .payload) 1 else try r.read(f32, "rate");
    if (rate == 0 or !model.validRate(rate)) return error.InvalidRate;
    const truncated: u32 = @intFromFloat(rate * 60);
    const frames = try r.read(?u32, "rateFrames");
    if (frames != null and frames.? != truncated) return error.InvalidRateFrames;
    const time: timing.Rate = if (frames != null) timing.Rate.fromSeconds(rate) else .{ .period = truncated, .missed = 0 };
    const instant = r.get("emission").is("InstantDamageEmissionModel");
    const stationary = try r.flag("stationary");
    const follows_target = instant and try r.flag("atTarget") and try r.get("filters").hasString("FilterAllExceptTargetModel");
    const camo = try r.read(bool, "camo");
    const cap = try r.value(f32, "maxPierce", 0);
    const reach = if (role == .payload) 0 else try r.read(f32, "range");
    var x = Attack{
        .attack_name = try a.dupe(u8, try r.value(Text, "attackName", "")),
        .weapon_name = try a.dupe(u8, try r.value(Text, "name", "")),
        .projectile_name = try a.dupe(u8, try r.value(Text, "projectile", "")),
        .step = if (instant or stationary) 0 else try r.read(f32, "projectileSpeed") * travel.step,
        .lifetime = if (instant and !r.get("bounce").exists())
            @max(1, try r.read(?u32, "ageFrames") orelse if (follows_target) @as(u32, std.math.maxInt(i32)) else 1)
        else
            try r.read(u32, "lifespanFrames"),
        .damage = try r.read(u32, "damage"),
        .pierce = try r.read(f32, "pierce"),
        .max_pierce = cap,
        .radius = try r.read(f32, "projectileRadius"),
        .rate = rate,
        .period = time.period,
        .missed_rate = time.missed,
        .reach = try r.value(f32, "attackRange", reach),
        .camo = camo,
        .sees_camo = try r.value(bool, "seesCamo", camo),
        .instant = instant,
        .count = @max(1, try r.value(u32, "arcCount", 1)),
        .flags = .{
            .arc_emission = r.get("emission").is("ArcEmissionModel"),
            .aim_at_bloon = try r.get("salvo").flag("aimAtBloon"),
            .use_air_rotation = try r.flag("useAirUnitRotation"),
        },
        .rotates = try r.value(bool, "rotates", try r.value(f32, "angle", 0) != 360),
        .eject = .{ try r.value(f32, "ejectX", 0), try r.value(f32, "ejectY", 0), try r.value(f32, "ejectZ", 0) },
    };
    const behaviors = r.get("behaviors");
    slots.chip_map = try behaviors.hasString("ChipMapBasedObjectModel");
    slots.expire_on_boss_spawn = try behaviors.hasString("ExpireProjectileOnBossSpawnedModel");
    slots.cant_be_reflected = try behaviors.hasString("CantBeReflectedModel");
    slots.power_projectile = try behaviors.hasString("PowerProjectileModel");
    slots.focus_rate = try r.value(f32, "focusRate", 1);
    slots.first_strike = try r.flag("firstStrike");
    slots.mana = try r.read(?u32, "manaOnEmit");
    slots.random_angle = try r.get("weaponRules").value(f32, "randomAngle", 0);
    slots.rail_bound = r.get("rail").exists();
    if (cap > 0) x.pierce = @min(cap, x.pierce);
    if (x.pierce <= 0 or x.period == 0 or x.count > 1000 or (!instant and !stationary and x.step <= 0)) return error.InvalidAttack;
    slots.tornado = r.get("weaponId").is("Tornado");
    try r.assign(a, &x, .{
        .animation = "animationOffsetFrames",
        .immune = "immune",
        .pass_immune = "passImmune",
        .distribute = "distribute",
        .offset = "offset",
        .arc_step = "slice",
        .rotation_offset = "rotationOffset",
        .global = "isGlobalRange",
        .cap = "maxDamage",
        .ignore_multipliers = "ignoreMultipliers",
        .through = "throughWalls",
        .ignore_blockers = "ignoreBlockers",
        .blocker = "vsBlockerRadius",
        .collision_sight = "collisionNeedsSight",
        .shared = "shared",
        .minimum = "minimumRange",
        .fixed_range = "fixedRange",
        .lifespan = "lifespan",
        .angle = "angle",
    });
    try r.assign(a, slots, .{
        .projectile_fan = "projectileFan",
        .share_sight = "shareSight",
        .rotate_air_unit = "rotateAirUnit",
        .attack_origin = "attackOrigin",
        .use_main_rotation = "useMainRotation",
        .rotate_during_throw = "rotateDuringThrow",
        .random_rate = "randomRate",
        .below_life = "belowLife",
        .per_shield = "perShield",
        .shield_on_pop = "shieldOnPop",
        .wrath = "wrath",
        .primordial = "primordial",
        .lightning = "lightning",
        .bound = "bound",
        .multi_instant = "multiInstant",
        .ward = "ward",
        .trap = "trap",
        .mine_delay = "mineDelay",
        .seeking_mine = "seekingMine",
        .closest_marker = "closestMarker",
        .shark_launcher = "sharkLauncher",
        .falcon = "falcon",
        .trance = "trance",
        .keep_empty = "keepEmpty",
        .pause_others = "pauseOthers",
        .affliction = "affliction",
        .clear_on_exit = "clearOnExit",
        .burst_angles = "burstAngles",
        .zero_rotation = "zeroRotation",
        .elite = "elite",
    });
    // StripChildren.Collide (1014520) survives a zero cashPerTier on
    // IncreaseBloonWorthWithTier (fe73c0). PCAT reserves zero for absent.
    if (try r.read(?f32, "trojan")) |cash| slots.trojan = if (cash == 0) -1 else cash;
    const limit = r.get("vineLimit");
    if (limit.exists()) {
        const max = try (try limit.at(0)).number(u32);
        if ((slots.multi_instant == 0 and max != 1) or slots.multi_instant > max) return error.InvalidVine;
        slots.vine = try std.math.add(u32, try r.read(u32, "vineAge"), try (try limit.at(1)).number(u32));
    }
    if (r.get("undead").exists() and (!try r.get("undead").flag("prince") or r.get("alternate").exists())) slots.undead = try r.get("undead").decode(a, @import("../catalog/types/necro.zig").Wave);
    try travel.apply(a, r, &x, slots);
    return x;
}
