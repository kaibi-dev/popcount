//! Translate collision and targeting gates, preserving both exclusion and
//! grouped inclusion rules. Null denotes an unknown rule, {} no restrictions.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

pub const Options = struct {
    damage: ?Record = null,
    extra: ?Record = null,
    marking: bool = false,
    fighter: bool = false,
    parent_range: bool = false,
};

pub fn describe(a: Allocator, source: ?Record, options: Options) !Node {
    const parent = source orelse return out.object();
    var items = if (parent.has("filters")) try parent.children("filters") else graph.Children{ .graph = parent.graph, .items = &.{} };
    var extra = options.extra;
    var exclude = out.array(a);
    var flags = out.object();
    var mask: i32 = 0;
    var glue: i32 = 0;
    while (try items.next() orelse extra) |r| {
        if (extra != null and r.id == extra.?.id) extra = null;
        if (r.any(&.{ "FilterInvisibleModel", "FilterInvisibleSubIntelModel", "FilterAllExceptTargetModel", "FilterIfAttackHasTargetModel" })) continue;
        if (options.parent_range and r.is("FilterParentTowerRangeModel")) continue;
        if (r.is("FilterWithChanceModel")) {
            try out.put(a, &flags, "chance", r.value("filterChance"));
        } else if (r.is("FilterOutTagModel")) {
            try out.add(a, &exclude, r.value("tag"));
            for ([_]Text{ "MibMutator", "TakeAim", "HitBlack" }) |key| {
                if (try r.contains("disableWhenSupportMutatorIDs", key)) try out.append(a, &flags, key, r.value("tag"));
            }
        } else if (r.is("FilterOutBloonModel")) {
            try out.append(a, &flags, "excludeBase", r.value("bloonId"));
        } else if (r.is("FilterWithTagsModel") or r.is("FilterWithTagModel")) {
            var tags = out.array(a);
            if (r.is("FilterWithTagModel")) {
                try out.add(a, &tags, r.value("tag"));
                for ([_]Text{ "moabTag", "camoTag", "growTag", "fortifiedTag" }, [_]Text{ "Moabs", "Camo", "Grow", "Fortified" }) |k, name| {
                    if (try r.flag(k)) try out.add(a, &tags, name);
                }
            } else tags = try out.node(a, try r.values("tags"));
            if (try r.flag("inclusive")) {
                for (try tags.list()) |v| try out.add(a, &exclude, v);
            } else try out.append(a, &flags, "require", tags);
        } else if (options.marking and r.is("FilterMarkedToPopModel")) {
            continue;
        } else if (r.is("FilterMoabModel")) {
            try out.put(a, &flags, "moab", !try r.flag("flip"));
        } else if (r.is("FilterOnlyCamoInModel")) {
            try out.put(a, &flags, "onlyCamo", true);
        } else if (r.is("FilterMutatedTargetModel")) {
            const states = try r.values("mutationIds");
            const ids = if (states.len != 0) try out.node(a, states) else try out.node(a, .{r.value("mutationId")});
            try out.append(a, &flags, "states", .{ .ids = ids, .inverse = r.value("inverse") });
        } else if (r.is("FilterOfftrackModel")) {
            try out.put(a, &flags, "onTrack", true);
        } else if (r.is("FilterOutOffscreenModel")) {
            try out.put(a, &flags, "onScreen", try r.flag("includeBloonRadius") and try flags.value(bool, "onScreen", true));
        } else if (r.is("FilterBadImmunityModel")) {
            try out.add(a, &exclude, "Bad");
            try out.add(a, &exclude, "Boss");
        } else if (r.is("FilterTargetAngleModel") and try r.flag("ignoreTowerRotation")) {
            try out.put(a, &flags, "sector", .{ r.value("baseTowerRotationOffset"), r.value("fieldOfView") });
        } else if (r.is("FilterBloonsToWithinAngleModel") and r.truth("useTowerOrigin")) {
            try out.put(a, &flags, "sector", .{ r.value("originDegrees"), r.value("angleDegrees") });
        } else if (options.fighter and r.is("FilterTargetAngleModel")) {
            continue;
        } else if (r.is("FilterTargetAngleModel") and parent.is("AttackFilterModel")) {
            try out.put(a, &flags, "sector", .{ r.value("baseTowerRotationOffset"), r.value("fieldOfView") });
            try out.put(a, &flags, "relative", true);
        } else if (r.is("FilterConeAngleModel") and parent.is("ProjectileModel")) {
            try out.extend(a, &flags, .{ .cone = r.value("angle"), .inside = r.value("inclusive") });
        } else if (r.is("FilterFrozenBloonsModel")) {
            mask |= 16;
        } else if (r.is("FilterGlueLevelModel")) {
            glue = try r.int("glueLevel");
        } else if (r.is("FilterBloonIfDamageTypeModel")) {
            const damage = try r.child("damageModel") orelse options.damage;
            mask |= try r.int("ifCantHitBloonProperties") & if (damage) |d| try d.int("immuneBloonProperties") else @as(i32, -1);
        } else if (r.is("FilterOveridingMutatedTargetModel") and !r.truth("mutationId")) {
            continue;
        } else return .{};
    }
    if (flags.nonempty() or exclude.nonempty() or mask != 0 or glue != 0) try out.extend(a, &flags, .{ .exclude = exclude, .properties = mask, .glue = glue });
    return flags;
}

pub fn modifier(a: Allocator, m: Record) !Node {
    if (m.has("bloonStates")) {
        const tags = if (m.has("bloonTypes")) try m.values("bloonTypes") else &.{};
        return out.node(a, .{ .tags = tags, .unconditional = m.has("bloonState") and !m.truth("bloonState") and tags.len == 0, .matchId = true, .exact = !m.truth("includeChildren"), .states = try m.values("bloonStates"), .allStates = m.value("mustIncludeAllStates"), .mustIncludeAllTags = false, .ignoreTag = false, .applyOverMaxDamage = m.value("applyOverMaxDamage"), .damageMultiplier = m.value("damageMultiplier"), .damageAddative = m.value("damageAdditive") });
    }
    if (m.is("DamageModifierForBloonTypeModel")) {
        return out.node(a, .{ .tags = try m.values("bloonIds"), .matchId = true, .exact = !try m.flag("includeChildren"), .mustIncludeAllTags = false, .ignoreTag = false, .applyOverMaxDamage = false, .damageMultiplier = m.value("damageMultiplier"), .damageAddative = m.value("damageAdditive") });
    }
    var result = try out.fields(a, m, &.{ "damageMultiplier", "damageAddative", "mustIncludeAllTags", "applyOverMaxDamage", "ignoreTag" });
    try out.put(a, &result, "tags", try m.values("tags"));
    if (m.is("DamageModifierOnRetargetModel")) try out.put(a, &result, "retarget", true);
    return result;
}
