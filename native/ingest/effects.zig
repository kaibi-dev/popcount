//! Resolve the engine's named immunity, state and damage filters into the
//! indexed layer table. Attached projectiles share the regular attack graph.
const std = @import("std");
const json = @import("json.zig");
const Node = json.Node;
const Text = json.Text;
const Table = @import("layers.zig").Table;
const model = @import("../catalog/model.zig");
const status = @import("../catalog/types/status.zig");
const Builder = @import("attacks.zig").Builder;

pub fn condition(t: *Table, r: Node) !model.Filter {
    if (!r.exists()) return .{};
    var out = model.Filter{};
    try r.assign(t.a, &out, .{ .properties = "properties", .moab = "moab", .camo = "onlyCamo", .cone = "cone", .inside = "inside", .sector = "sector", .relative = "relative", .glue = "glue", .on_track = "onTrack", .on_screen = "onScreen", .chance = "chance" });
    out.exclude = try t.mask(r.get("exclude"));
    out.mib = try t.mask(r.get("MibMutator"));
    out.take_aim = try t.mask(r.get("TakeAim"));
    out.hit_black = try t.mask(r.get("HitBlack"));
    const exclude = try r.items("excludeBase");
    const needs = r.get("requireBase");
    const required = (try needs.list()).len > 0;
    if (exclude.len > 0 or required) {
        var ids: std.ArrayList(u32) = .empty;
        for (t.info, 0..) |l, i| {
            var omit = required and !try needs.hasString(l.base);
            for (exclude) |part| {
                if (std.mem.indexOf(u8, l.base, try part.string()) != null) omit = true;
            }
            if (omit) try ids.append(t.a, @intCast(i));
        }
        out.exclude_layers = ids.items;
    }
    const states = try r.items("states");
    const matches = try t.a.alloc(status.Match, states.len);
    for (matches, states) |*m, q| m.* = .{ .names = try q.get("ids").strings(t.a), .present = try q.read(bool, "inverse") };
    out.states = matches;
    const groups = try r.items("require");
    const masks = try t.a.alloc(u64, groups.len);
    for (masks, groups) |*bits, g| bits.* = try t.mask(g);
    out.require = masks;
    if (out.chance) |chance| if (chance < 0 or chance > 1) return error.InvalidChance;
    return out;
}

pub fn modifier(t: *Table, r: Node) !model.Modifier {
    const tags = r.get("tags");
    const names = try r.get("states").strings(t.a);
    const match = try r.flag("matchId");
    // DamageModifierForBloonState.IsCheckPassed (fd8f20) accepts an
    // empty state key before trying to enumerate mutators.
    const always = try r.flag("unconditional") and names.len == 0;
    var ids: std.ArrayList(u32) = .empty;
    if (match) for (0..t.layers.len) |i| {
        const layer = t.row(i);
        if (try tags.hasString(try layer.value(Text, "id", try layer.value(Text, "name", "")))) try ids.append(t.a, @intCast(i));
    };
    const result = model.Modifier{
        .tags = try t.mask(tags),
        .every = always or try r.read(bool, "mustIncludeAllTags"),
        .retarget = try r.flag("retarget"),
        .invert = try r.read(bool, "ignoreTag"),
        .multiplier = try r.read(f32, "damageMultiplier"),
        .add = try r.read(f32, "damageAddative"),
        .uncapped = try r.read(bool, "applyOverMaxDamage"),
        .no_tags = (try tags.list()).len == 0,
        .by_id = ids.items,
        .exact = !always and match and try r.flag("exact"),
        .states = names,
        .all_states = try r.flag("allStates"),
    };
    if (!always and result.no_tags and !(result.retarget and result.invert) and names.len == 0 and (result.multiplier != 1 or result.add != 0)) return error.InvalidDamageModifier;
    return result;
}

pub fn modifiers(t: *Table, r: Node) ![]const model.Modifier {
    const rows = try r.list();
    const out = try t.a.alloc(model.Modifier, rows.len);
    for (rows, out) |q, *m| m.* = try modifier(t, q);
    return out;
}

fn stun(key: Text) bool {
    for ([_]Text{ "Stun:Weak", "Stun:Strong", "Snowstorm:Regular:Freeze", "Snowstorm:Regular:DamageBlock", "SlowMaimMoab", "SlowMaimBfb", "SlowMaimZomg", "SlowMaimDdt", "MaimBad", "Knockback", "Sabotage" }) |id| if (std.mem.indexOf(u8, key, id) != null) return true;
    return false;
}

fn persists(key: Text) bool {
    for ([_]Text{ "Wind", "DistributeToChildrenSet", "SpiritOfTheForestClose", "SpiritOfTheForestMedium", "SpiritOfTheForestFar", "CarpetSpikes", "Stun:BigSqueeze", "TimeStopBloons", "BlackResist", "RemoveBloonProperty", "ReanimationBlocker", "BossBloonBuffSpeed", "BossBloonBuffInRadius", "Gyrfalcon", "Haunt", "KineticChargeDisplay", "Trance", "bombSlow", "KineticChargeDisplayTinkerfairy" }) |id| if (json.eq(key, id)) return true;
    return false;
}

fn unstable(b: *Builder, event: Node) anyerror![]const u32 {
    const damage = event.get("unstable");
    if (!damage.exists()) return &.{};
    const t = b.layers;
    var variants: std.AutoHashMapUnmanaged([2]u32, u32) = .empty;
    const ids = try b.a.alloc(u32, t.info.len);
    for (t.info, t.layers, ids) |info, l, *id| {
        const pair = if (damage.has(info.base)) damage.get(info.base) else damage.get("");
        var values = try pair.decode(b.a, [2]u32);
        if (l.moab and l.fortified) for (&values) |*v| {
            v.* = try std.math.mul(u32, v.*, 2);
        };
        const slot = try variants.getOrPut(b.a, values);
        if (!slot.found_existing) {
            const n = try b.variant(event.get("shot"), .payload);
            b.attacks.items[n].damage = values[0];
            var slots = model.AttackBehavior.edit(b.attacks.items[n].behaviors);
            slots.moab_damage = values[1];
            b.attacks.items[n].setBehaviors(try model.AttackBehavior.build(&slots, b.a));
            slot.value_ptr.* = n;
        }
        id.* = slot.value_ptr.*;
    }
    return ids;
}

pub fn mutation(b: *Builder, r: Node) anyerror!status.Spec {
    const t = b.layers;
    const name = try r.str("id");
    const event = r.get("attached");
    const dot = r.get("dot");
    const clock = if (dot.exists()) dot else event;
    const tag = try r.value(Text, "tag", "");
    const table = r.get("maim");
    const variants = try unstable(b, event);
    const payload = try b.register(event.get("shot"), .payload);
    const filter = try condition(t, r.get("filters"));
    const rows = try r.items("adjustments");
    const adjustments = try b.a.alloc(status.Adjustment, rows.len);
    for (adjustments, rows) |*out, q| {
        out.* = .{ .tags = try t.mask(q.get("tags")), .invert = try q.flag("invert"), .reset = try q.flag("reset"), .prevent = try q.flag("prevent"), .speed = try q.value(f32, "speed", 1), .duration = try q.value(f32, "duration", 1), .override = try q.value(u32, "override", 0) };
        if (out.tags == 0) return error.InvalidStatusAdjustment;
    }
    var maim: std.ArrayList(status.Maim) = .empty;
    if (table.exists()) for (try table.keys()) |key| try maim.append(b.a, .{ .tags = try t.tag(key), .duration = try table.read(u32, key) });
    const spec = status.Spec{
        .kind = try r.read(@FieldType(status.Spec, "kind"), "kind"),
        .name = name,
        .frames = try r.read(u32, "frames"),
        .layers = try r.read(u32, "layers"),
        .after = try r.flag("after"),
        .glue = try r.value(u32, "glue", 0),
        .speed = try r.value(f32, "speed", 1),
        .moabs = try r.flag("moabs"),
        .haunt = if (r.get("haunt").exists()) try r.get("haunt").record(b.a, @import("../catalog/types/heroes.zig").Corvus.Haunt, .{
            .attack = try b.register(r.get("haunt").get("shot"), .payload),
        }) else null,
        .leak_multiplier = try r.value(f32, "leakMultiplier", 1),
        .block_growth = try r.flag("blockGrowth"),
        .on_collision = try r.value(u32, "onCollision", 0),
        .hex = try r.value(f32, "hex", 0),
        .adjustments = adjustments,
        .filter = filter,
        .on_damage = try r.flag("onlyDamage"),
        .dont_copy = try r.flag("dontCopy"),
        .knockback = try r.get("knockback").decode(b.a, ?[3]f32),
        .maim = maim.items,
        .bonus = try r.value(u32, "bonus", 0),
        .cold_bonus = try r.value(u32, "coldBonus", 0),
        .strip = try r.value(u32, "strip", 0),
        .tag = if (tag.len == 0) 0 else try t.tag(tag),
        .chance = try r.value(f64, "chance", 0),
        .retain = try r.flag("retain") or persists(name),
        .stun = stun(name),
        .mark = try r.value(f32, "mark", 0),
        .no_refresh = try r.flag("noRefresh"),
        .unique = try r.flag("unique"),
        .cascade = try r.flag("cascadeMutators"),
        .event = try event.value(@FieldType(status.Spec, "event"), "event", .none),
        .payload = payload,
        .unstable = variants,
        .ignore_frame = try event.flag("ignore"),
        .self_hit = try event.flag("selfHit"),
        .emit_on_destroy = try event.flag("emitOnDestroy"),
        .reward = try r.get("cashOnPop").decode(b.a, ?[2]f32),
        .dot = if (dot.exists()) try b.periodic(try dot.read(u32, "damage"), try dot.read(u32, "immune"), try dot.read(bool, "distribute"), try modifiers(t, dot.get("modifiers"))) else model.none,
        .interval = if (dot.exists() or event.get("event").is("ProjectileOverTimeModel")) try clock.read(u32, "interval") else 0,
        .delay = try clock.value(u32, "delay", 0),
        .immediate = try clock.flag("immediate"),
    };
    if (name.len == 0 or spec.frames == 0 or spec.chance < 0 or spec.chance > 1) return error.InvalidMutation;
    if (spec.dot != model.none) {
        const damage = &b.attacks.items[spec.dot];
        damage.override_distribution = try dot.flag("overrideDistribution");
        var slots = model.AttackBehavior.edit(damage.behaviors);
        slots.cash_scale = try @import("impact.zig").cashRules(b.a, try dot.items("cashScale"));
        damage.setBehaviors(try model.AttackBehavior.build(&slots, b.a));
    }
    if (spec.hex < 0 or spec.hex > 1 or spec.hex > 0 and (spec.dot == model.none or spec.interval == 0)) return error.InvalidHex;
    return spec;
}
