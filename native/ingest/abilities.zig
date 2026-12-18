//! Translate active and passive abilities to the tagged effects used at cast
//! time. Embedded attack groups and summoned units reference the same tables
//! as their tower, so both paths undergo the same validation.
const std = @import("std");
const powers = @import("../powers/powers.zig");
const Effect = powers.Effect;
const Builder = @import("attacks.zig").Builder;
const json = @import("json.zig");
const Node = json.Node;
const Text = json.Text;
const fx = @import("effects.zig");
const units = @import("units.zig");

pub fn grapple(b: *Builder, r: Node) !@import("../catalog/types/weapons.zig").Grapple.Spec {
    const attack = try b.periodic(1000000000, 0, true, &.{});
    b.attacks.items[attack].override_distribution = true;
    return r.record(b.a, @import("../catalog/types/weapons.zig").Grapple.Spec, .{
        .attack = attack,
        .excluded = try b.layers.mask(r.get("excluded")),
        .large = try b.layers.tag("Zomg"),
        .huge = try b.layers.tag("Bad"),
    });
}

pub fn load(b: *Builder, t: Node) ![]const powers.Spec {
    const rows = try t.items("abilities");
    const abilities = try b.a.alloc(powers.Spec, rows.len);
    for (rows, abilities) |r, *out| {
        const passive = try r.items("passive");
        const events = try b.a.alloc(@import("../catalog/types/ability.zig").Event, passive.len);
        for (passive, events) |p, *v| v.* = if (p.is("PreLeak")) .pre else if (p.is("Leak")) .leak else if (p.is("LivesLost")) .lost else if (p.is("RoundEnd")) .end else return error.UnsupportedPassive;
        const list = try r.items("effects");
        const effects = try b.a.alloc(Effect, list.len);
        for (list, effects) |q, *e| e.* = try effect(b, q);
        out.* = try r.record(b.a, powers.Spec, .{ .passive = events, .effects = effects });
    }
    return abilities;
}

fn immunity(b: *Builder, excluded: Node) ![]const bool {
    const names = [_]Text{ "Red", "Blue", "Green", "Yellow", "Pink", "Black", "White", "Purple", "Zebra", "Lead", "Rainbow", "Ceramic", "Moab", "Bfb", "Zomg", "Ddt", "Bad", "AuraBloon", "DiamondBloon", "DoshBloon", "DynamiteBloon", "GlassBloon", "RetributionBloon", "RingleaderBloon" };
    const allowed = try b.a.alloc(bool, b.layers.info.len);
    for (allowed, b.layers.info) |*ok, l| {
        ok.* = false;
        for (names) |kind| if (json.eq(l.base, kind)) {
            ok.* = !try excluded.hasString(kind);
            break;
        };
    }
    return allowed;
}

fn group(b: *Builder, r: Node) ![]const powers.Weapon {
    const rows = try r.items("group");
    const out = try b.a.alloc(powers.Weapon, rows.len);
    for (out, rows) |*part, q| {
        const weapon = try q.need("weapon");
        const id = try b.register(weapon, .weapon);
        var starting = try weapon.value(u32, "customStartCooldownFrames", 0);
        if (!try weapon.flag("startInCooldown")) starting = 0 else if (starting == 0) {
            starting = b.attacks.items[id].period;
        }
        part.* = try q.record(b.a, powers.Weapon, .{ .attack = id, .starting = starting });
    }
    return out;
}

fn effect(b: *Builder, r: Node) !Effect {
    const kind = try r.read(std.meta.Tag(Effect), "kind");
    return switch (kind) {
        .rupture => .{ .rupture = .{ .attack = try b.register(r.get("shot"), .payload), .interval = try r.read(u32, "interval") } },
        .shift => .{ .shift = try r.record(b.a, @FieldType(Effect, "shift"), .{
            .attack = if (r.get("shot").exists()) try b.register(r.get("shot"), .payload) else @import("../catalog/model.zig").none,
        }) },
        .warcry => .{ .warcry = try r.record(b.a, @FieldType(Effect, "warcry"), .{
            .attack = try b.register(r.get("shot"), .payload),
        }) },
        .barrier => .{ .barrier = try r.record(b.a, @FieldType(Effect, "barrier"), .{
            .attack = try b.register(r.get("shot"), .payload),
            .filter = try fx.condition(b.layers, r.get("filter")),
        }) },
        .singleOut => .{ .singleOut = try r.record(b.a, @import("../catalog/types/weapons.zig").Sniper.Config, .{ .attack = try b.periodic(1, 0, true, &.{}) }) },
        .ammo => .{ .ammo = try r.record(b.a, @import("../catalog/types/income.zig").Resupply.Ammo, .{
            .maim = if (r.get("maim").exists()) try b.effect(r.get("maim")) else @import("../catalog/model.zig").none,
        }) },
        .rebirth => .{ .rebirth = try r.record(b.a, @import("../catalog/types/weapons.zig").Magus.Rebirth, .{
            .explosion = try b.register(r.get("explosion"), .payload),
            .zombie = try b.register(r.get("zombie"), .payload),
        }) },
        .spikeageddon => .{ .spikeageddon = try r.record(b.a, @FieldType(Effect, "spikeageddon"), .{ .attack = try b.register(r.get("shot"), .payload) }) },
        .eclipse => .{ .eclipse = try r.record(b.a, @FieldType(Effect, "eclipse"), .{ .include = try b.layers.mask(r.get("include")), .exclude = try b.layers.mask(r.get("exclude")) }) },
        .carpet => .{ .carpet = try r.record(b.a, @FieldType(Effect, "carpet"), .{ .attack = try b.register(r.get("shot"), .payload) }) },
        .primordial => .{ .primordial = try r.decode(b.a, @FieldType(Effect, "primordial")) },
        .sequence => .{ .sequence = try units.sequence(b, r) },
        .finalStrike => .{ .finalStrike = try r.record(b.a, @FieldType(Effect, "finalStrike"), .{
            .attack = try b.register(r.get("shot"), .payload),
        }) },
        .pulse => .{ .pulse = try b.register(r.get("shot"), .payload) },
        .cascade => .{ .cascade = try r.record(b.a, @FieldType(Effect, "cascade"), .{
            .attack = try b.register(r.get("shot"), .payload),
            .targets = try b.shop.mask(r.get("targets")),
        }) },
        .burial => .{ .burial = try r.record(b.a, @FieldType(Effect, "burial"), .{
            .attack = try b.register(r.get("shot"), .payload),
        }) },
        .missile => blk: {
            const payload = try b.register(r.get("payload"), .payload);
            const id = try b.periodic(0, 0, false, &.{});
            const a = &b.attacks.items[id];
            const missile = try r.record(b.a, @import("../catalog/types/projectiles.zig").Missile.Spec, .{ .payload = payload });
            a.setBehaviors(try b.a.dupe(@import("../catalog/model.zig").AttackBehavior, &.{.{ .missile = missile }}));
            a.camo = false;
            a.through = true;
            if (missile.area != null) a.filter.on_screen = true else a.filter.moab = true;
            a.lifetime = try r.read(u32, "lifetime");
            a.radius = try r.read(f32, "radius");
            a.reach = try r.read(f32, "reach");
            a.absolute_age = try r.flag("absolute");
            a.persist = try r.read(u32, "persist");
            break :blk .{ .missile = id };
        },
        .mine => blk: {
            const radius = try r.read(f32, "radius");
            const rule = @import("terrain.zig").SiteRule{ .name = "", .radius = radius, .category = 0, .types = &.{ "water", "shallowWater" } };
            break :blk .{ .mine = .{
                .attack = try b.register(r.get("shot"), .payload),
                .delay = try r.read(u32, "delay"),
                .radius = radius,
                .surfaces = try b.scene.surfaces(b.a, &.{rule}),
            } };
        },
        .flight => .{ .flight = try r.decode(b.a, @FieldType(Effect, "flight")) },
        .swarm => .{ .swarm = try units.drones(b, r) },
        .summon => .{ .summon = try units.unit(b, r) },
        .drops => .{ .drops = try r.get("items").decode(b.a, @FieldType(Effect, "drops")) },
        .syphon => .{ .syphon = try r.record(b.a, @FieldType(Effect, "syphon"), .{ .ignore = try b.layers.mask(r.get("ignore")) }) },
        .shells => .{ .shells = try r.record(b.a, @FieldType(Effect, "shells"), .{ .modifiers = try fx.modifiers(b.layers, r.get("modifiers")) }) },
        .barrage => .{ .barrage = try r.record(b.a, @FieldType(Effect, "barrage"), .{ .attack = try b.periodic(try r.read(u32, "amount"), try r.read(u32, "immune"), true, &.{}) }) },
        .grapple => .{ .grapple = try grapple(b, r) },
        .attack => .{ .attack = try r.record(b.a, powers.Attack, .{ .group = try group(b, r) }) },
        .blade => .{ .blade = try r.record(b.a, @FieldType(Effect, "blade"), .{ .weapon = try b.register(r.get("weapon"), .payload), .area = try b.register(r.get("area"), .payload) }) },
        .zap => .{ .zap = try r.record(b.a, @FieldType(Effect, "zap"), .{ .attack = try b.register(r.get("shot"), .payload) }) },
        .damageAll => blk: {
            // AbilityDamageAll.Activate (1122d10) sets both distribution
            // flags, so a blimp cannot block excess damage to its children.
            const attack = try b.periodic(try r.read(u32, "amount"), 0, true, &.{});
            b.attacks.items[attack].override_distribution = true;
            break :blk .{ .damageAll = try r.record(b.a, @FieldType(Effect, "damageAll"), .{ .attack = attack, .tags = try b.layers.mask(r.get("tags")) }) };
        },
        .immunity => .{ .immunity = .{ .duration = try r.read(u32, "duration"), .allowed = try immunity(b, r.get("exclude")) } },
        .zone => blk: {
            const Zone = @FieldType(Effect, "zone");
            const Buff = @FieldType(Zone, "buff");
            const buff = r.get("buff");
            const base = r.get("base");
            const bonus: Buff = if (buff.get("kind").is("damageModifier")) .{ .kind = .damageModifier, .value = 0, .modifier = try fx.modifier(b.layers, buff.get("value")) } else try buff.decode(b.a, Buff);
            var mask = if (base.nonempty()) try b.shop.mask(base) else b.shop.all();
            if (try r.flag("water")) mask &= @import("terrain.zig").aquatic(b.shop.rules, try r.flag("exclusive"));
            break :blk .{ .zone = try r.record(b.a, Zone, .{ .base = mask, .buff = bonus }) };
        },
        .morph => blk: {
            const weapon = try r.need("weapon");
            break :blk .{ .morph = try r.record(b.a, powers.Morph, .{
                .weapons = try b.weapons(weapon),
                .range = try weapon.read(f32, "range"),
                .camo = try weapon.flag("camo"),
                .targets = try weapon.get("targets").decode(b.a, []const @import("../catalog/model.zig").Target),
                .excluded = r.get("excluded").nonempty(),
                .towers = try b.shop.mask(r.get("towers")),
            }) };
        },
        inline else => |tag| blk: {
            const key = @tagName(tag);
            const T = @FieldType(Effect, key);
            const item = if (T == void) {} else if (@hasField(T, "towers")) try r.record(b.a, T, .{ .towers = try b.shop.mask(r.get("towers")) }) else try r.decode(b.a, T);
            break :blk @unionInit(Effect, key, item);
        },
    };
}
