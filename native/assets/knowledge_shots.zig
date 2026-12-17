//! Mutations which introduce new projectile branches. Keep them in the
//! decoded graph so the existing child-shot compiler owns timing and hits.
const std = @import("std");
const src = @import("source.zig");
const patch = @import("patch.zig");
const Record = @import("graph.zig").Record;
const Editor = patch.Editor;

// TinyTornadoesModModel.Mutate (16067c0) chooses just the first matching
// weapon, including the separate Superstorm weapon on a tier five.
pub fn tornado(e: *Editor, t: Record, scope: []const patch.Link, m: Record) !void {
    const tiers = try t.values("tiers");
    if (tiers.len < 2 or try tiers[0].integer() < 3) return;
    const parent = for (scope) |l| {
        const w = l.record;
        if (w.is("WeaponModel") and src.contains(w.name(), "Tornado")) break try w.require("projectile");
    } else return;
    const shot = try e.copy(try m.require("projectileModel"));
    if (try tiers[1].integer() >= 2) {
        const cleanse = try e.template("RemoveBloonModifiersModel");
        try e.set(cleanse, "_name", .{ .string = "RemoveBloonModifiers" });
        try e.set(cleanse, "cleanseRegen", .{ .boolean = true });
        for ([_]src.Text{ "cleanseCamo", "cleanseLead", "cleanseFortified", "cleanseOnlyIfDamaged" }) |key| {
            try e.set(cleanse, key, .{ .boolean = false });
        }
        for ([_]src.Text{ "bloonTagExcludeList", "bloonTagExplicitList" }) |key| try e.set(cleanse, key, try e.array(&.{}, false));
        try e.set(shot, "_name", .{ .string = try std.fmt.allocPrint(e.a, "{s}HeartOfOak", .{shot.name()}) });
        try e.append(shot, "behaviors", cleanse);
    }
    // OnGetDirection (f2c1d0) builds a fan relative to the parent's
    // direction. Compile that behavior into the normal arc representation.
    const rotation = try m.require("emissionBehaviorModel");
    const arc = try e.copy(try m.require("emissionModel"));
    const sweep = try rotation.number("angleInBetween") * @as(f32, @floatFromInt(try arc.int("Count") - 1));
    const start = if (rotation.truth("alwaysCentre")) -sweep * 0.5 else try rotation.number("startingOffset");
    try e.number(arc, "angle", sweep);
    try e.number(arc, "offset", start + sweep * 0.5);
    try e.set(arc, "useProjectileRotation", .{ .boolean = true });
    const expire = try e.template("CreateProjectileOnExpireModel");
    const exhaust = try e.template("CreateProjectileOnExhaustFractionModel");
    for ([_]Record{ expire, exhaust }) |trigger| {
        try e.set(trigger, "_name", .{ .string = "TinyTornadoes" });
        try e.set(trigger, "projectile", .{ .int = @intCast(shot.id) });
        try e.set(trigger, "emission", .{ .int = @intCast(arc.id) });
        try e.append(parent, "behaviors", trigger);
    }
    try e.set(expire, "useRotation", .{ .boolean = false });
    try e.set(expire, "useTargetPosition", .{ .boolean = false });
    try e.number(exhaust, "fraction", 1);
    try e.number(exhaust, "durationfraction", -1);
    try e.set(exhaust, "canCreateInBetweenRounds", .{ .boolean = false });
    try e.set(exhaust, "collideOnSubProjectile", .{ .boolean = false });
    try e.set(exhaust, "passOnCollidedWith", .{ .boolean = true });
}

// TowerProjectileFilterMutator.Mutate (1256970) runs on the leashed
// tower. FilterInTowerTiers.FilterTowerModel checks all three paths.
pub fn beams(e: *Editor, tower: Record, model: Record) !void {
    const base = try model.find("towerFilters", "FilterInBaseTowerIdModel") orelse return error.MissingTowerFilter;
    if (!try base.contains("baseIds", try tower.text("baseId"))) return;
    const f = try model.find("towerFilters", "FilterInTowerTiersModel") orelse return error.MissingTowerFilter;
    const tiers = try tower.values("tiers");
    if (tiers.len != 3) return error.InvalidTeamRule;
    inline for ([_]src.Text{ "path1", "path2", "path3" }, 0..) |path, i| {
        const tier = try tiers[i].integer();
        if (tier < try f.int(path ++ "MinTier") or tier > try f.int(path ++ "MaxTier")) return;
    }
    const leash = try tower.behavior("BeastHandlerLeashModel") orelse return error.MissingPet;
    const target = try model.text("modelNameToAddTo");
    for ([_]src.Text{ "towerModel", "towerModelSecond" }) |key| {
        const pet = try leash.child(key) orelse continue;
        for (try e.descendants(pet)) |l| {
            const p = l.record;
            if (!p.is("ProjectileModel") or !p.value("id").is(target)) continue;
            var it = try model.children("projectileBehaviorModels");
            while (try it.next()) |q| try e.append(p, "behaviors", q);
        }
    }
}
