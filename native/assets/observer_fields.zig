//! Project the same fields as Observer.TowerInfo and WeaponInfo directly
//! from the selected graph. This view deliberately precedes simulator
//! transformations such as splitting a necromancer launcher into a unit,
//! or appending the weapons of a summoned totem.
const std = @import("std");
const out = @import("output.zig");
const Record = @import("graph.zig").Record;
const Compiler = @import("compiler.zig").Compiler;
const Node = out.Node;
const Text = out.Text;

pub fn tower(c: *const Compiler, t: Record) !Node {
    const a = c.a;
    var targets = out.array(a);
    for (try t.values("targetTypes")) |v| try out.add(a, &targets, (try v.pair())[0]);
    var attacks = out.array(a);
    var it = try t.list();
    while (try it.next()) |attack| {
        if (!attack.has("weapons")) continue;
        var weapons = out.array(a);
        var slots = try attack.children("weapons");
        while (try slots.next()) |w| try out.add(a, &weapons, try weapon(c, w));
        var row = try out.fields(a, attack, &.{ "range", "offsetX", "offsetY", "attackThroughWalls", "framesBeforeRetarget" });
        try out.extend(a, &row, .{ .name = attack.name(), .behaviors = try types(a, attack, "behaviors"), .weapons = weapons });
        try out.add(a, &attacks, row);
    }
    var result = try out.fields(a, t, &.{ "range", "radius", "tier", "isGlobalRange", "ignoreBlockers", "blockSelling" });
    try out.extend(a, &result, .{
        .name = t.name(),
        .BaseId = t.value("baseId"),
        .cost = c.rules.towerCost(try t.number("cost")),
        .tiers = try t.values("tiers"),
        .targets = if (t.truth("targetTypes")) targets else null,
        .upgrades = try @import("tower.zig").offers(c, t, true),
        .attacks = attacks,
    });
    return result;
}

fn types(a: std.mem.Allocator, r: Record, key: Text) !Node {
    if (!r.truth(key)) return .{};
    var it = try r.children(key);
    var names = out.array(a);
    while (try it.next()) |child| {
        // The loader disambiguates classes sharing a short name with
        // namespace prefixes. GetIl2CppType().Name returns the short name.
        const name = child.kind();
        const split = if (std.mem.startsWith(u8, name, "Assets_Scripts_")) std.mem.lastIndexOfScalar(u8, name, '_') else null;
        try out.add(a, &names, if (split) |i| name[i + 1 ..] else name);
    }
    return names;
}

fn weapon(c: *const Compiler, w: Record) !Node {
    const a = c.a;
    const projectile = try w.child("projectile");
    const emission = try w.child("emission");
    var result = try @import("launcher.zig").loadout(c, w, projectile, emission);
    // WeaponInfo reads the model before RateBasedAnimationOffset.Initialise
    // scales an instance's offset. Keep the scaled value in loadout only.
    try out.put(a, &result, "animationOffsetFrames", try w.frames("animationOffset"));
    try out.put(a, &result, "customStartCooldownFrames", try w.frames("customStartCooldown"));
    try out.put(a, &result, "weaponBehaviors", try types(a, w, "behaviors"));
    if (emission) |e| try out.put(a, &result, "emission", e.kind());
    if (projectile) |p| {
        try out.put(a, &result, "behaviors", try types(a, p, "behaviors"));
        // The observer casts specifically to DamageModifierForTagModel.
        // Retarget, ID, and state modifiers remain in the simulation view.
        var tags = out.array(a);
        var effects = try p.list();
        while (try effects.next()) |m| {
            if (m.is("DamageModifierForTagModel")) try out.add(a, &tags, try @import("filters.zig").modifier(a, m));
        }
        try out.put(a, &result, "modifiers", tags);
        // WeaponInfo queries TravelStraitModel. Age, curved paths and
        // TravelAlongPath supply simulation timing via other behaviors.
        var it = try p.list();
        while (try it.next()) |behavior| {
            if (behavior.any(&.{ "TravelStraitModel", "TravelCurvyModel", "TravelStraitSlowdownModel" })) {
                const speed = try behavior.number("speed");
                try out.extend(a, &result, .{ .projectileSpeed = speed, .speedFrames = speed * @as(f32, 1.0 / 60.0), .lifespanFrames = out.ticks(try behavior.number("lifespan"), 0.5) });
                break;
            }
        } else try out.extend(a, &result, .{ .projectileSpeed = null, .speedFrames = null, .lifespanFrames = null });
    }
    return result;
}
