//! Weapons whose projectile delivers a buff, creates a pickup or launches
//! another tower. A child goes through the same model compiler as a parent.
const std = @import("std");
const src = @import("source.zig");
const graph = @import("graph.zig");
const out = @import("output.zig");
const filter = @import("filters.zig");
const resolve = @import("resolve.zig");
const launcher = @import("launcher.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;

pub fn mixture(c: *const Compiler, attack: Record, p: Record, row: *Node) !void {
    const a = c.a;
    const friendly = try attack.behavior("TargetFriendlyModel");
    const selector = friendly orelse try attack.behavior("BrewTargettingModel") orelse return;
    const acid = friendly != null;
    const buff = try p.behavior(if (acid) "AddAcidicMixtureToProjectileModel" else "AddBerserkerBrewToProjectileModel") orelse return;
    const check = try buff.find("towerBehaviors", if (acid) "AcidicMixtureCheckModel" else "BerserkerBrewCheckModel") orelse return;
    var recipe = try out.node(a, .{ .charges = check.value("maxCount"), .cap = buff.value("cap"), .acid = acid });
    if (acid) {
        var mods = out.array(a);
        var it = try buff.children("projBehaviors");
        while (try it.next()) |m| try out.add(a, &mods, try filter.modifier(a, m));
        var exclude = out.array(a);
        var values = std.mem.splitScalar(u8, try selector.text("ignoreList"), ',');
        while (values.next()) |key| try out.add(a, &exclude, key);
        try out.extend(a, &recipe, .{ .permanent = buff.value("mutationId").is("AcidicMixturePermaBuff"), .exclude = exclude, .modifiers = mods });
    } else {
        const remove = buff.value("mutatorsToRemove").text() catch "";
        try out.extend(a, &recipe, .{
            .permanent = try buff.number("lifespan") < 0,
            .level = if (remove.len == 0) 1 else std.mem.countScalar(u8, remove, ',') + 2,
            .exclude = try selector.values("towerIgnoreList"),
            .duration = @max(0, try buff.frames("lifespan")),
            .block = @max(0, try buff.frames("rebuffBlockTime")),
            .damage = buff.value("damageUp"),
            .pierce = buff.value("pierceUp"),
            .range = buff.value("rangeUp"),
            .rate = buff.value("rateUp"),
        });
    }
    try out.extend(a, row, .{ .mixture = recipe, .collidable = false });
}

pub fn trap(c: *const Compiler, w: Record, p: Record, row: *Node) !void {
    const trees = try p.behavior("WallOfTreesModel");
    const eat = trees orelse try p.behavior("EatBloonModel") orelse return;
    const limit = try w.behavior("LimitProjectileModel") orelse return;
    if (try limit.int("limit") != 1 or eat.truth("noSpawnCash")) return;
    const full = try eat.require("projectile");
    const pickup = try full.behavior("PickupModel") orelse return;
    const cash = try full.behavior("CashModel") orelse return;
    const age = try full.behavior("AgeModel") orelse return;
    if (!limit.value("projectileId").is(try p.text("id"))) return;
    var scatter = Node{};
    if (trees != null) {
        const emission = try eat.require("emission");
        if (!emission.is("RandomEmissionModel") or !limit.truth("limitByDestroyedPriorProjectile")) return;
        const travel = try full.behavior("FollowPathModel") orelse return;
        const path = try travel.values("path");
        if (path.len != 2 or path[1] != .tuple or path[1].tuple.len != 3 or path[1].tuple[0].truth() or path[1].tuple[2].truth()) return;
        scatter = try out.node(c.a, .{
            .count = emission.value("count"),
            .angle = emission.value("angle"),
            .distance = path[1].tuple[1],
            .speed = travel.value("speed"),
        });
        try out.put(c.a, row, "atTarget", true);
    } else if (!full.value("id").is("Full")) return;
    try out.extend(c.a, row, .{
        .trap = .{
            .capacity = eat.value("rbeCapacity"),
            .full = if (trees == null) try out.node(c.a, .{ .name = full.name(), .pierce = full.value("pierce") }) else Node{},
            .scatter = scatter,
            .bonus = try eat.number("rbeCashMultiplier") - 1,
            .cooldown = limit.value("delayInFrames"),
            .shared = limit.value("globalForPlayer"),
            .pickup = .{ .delay = try pickup.frames("delay"), .duration = try age.frames("lifespan"), .collect = pickup.value("collectRadius"), .salvage = cash.value("salvage") },
        },
        .zeroRotation = try w.behavior("ZeroRotationModel") != null,
    });
}

pub fn necro(c: *const Compiler, w: Record, e: Record, row: *Node) !void {
    if (try w.behavior("NecroEmissionFilterModel") == null or !row.get("rail").nonempty()) return;
    const prince = e.is("PrinceOfDarknessEmissionModel");
    var config = try out.node(c.a, .{ .prince = prince, .scatter = e.value("maxPathRandomRange"), .radius = e.value("maxPathOffset") });
    if (prince) {
        try out.put(c.a, &config, "minimum", e.value("minPiercePerBloon"));
        var alt = try launcher.loadout(c, w, try e.child("alternateProjectile"), e);
        try out.put(c.a, &alt, "emission", "SingleEmissionModel");
        try out.extend(c.a, row, .{ .alternate = alt, .swapEvery = 1 });
    } else try out.extend(c.a, &config, .{
        .minimum = e.value("minBloonsSpawnedPerWave"),
        .maximum = e.value("maxBloonsSpawnedPerWave"),
        .limit = e.value("maxRbeSpawnedPerSecond"),
        .extra = e.value("maxPiercePerBloon"),
        .capacity = e.value("maxRbeStored"),
        .decay = e.value("roundsBeforeDecay"),
        .rate_unit = e.value("rateRbePerStack"),
        .rate_cap = e.value("rateStackMax"),
        .damage_unit = e.value("damageRbePerStack"),
        .damage_cap = e.value("damageStackMax"),
    });
    try out.extend(c.a, row, .{ .emission = "SingleEmissionModel", .undead = config });
}

pub fn sentry(c: *const Compiler, attack: Record, p: Record, row: *Node) !void {
    const a = c.a;
    const points = try attack.behavior("RandomPositionModel") orelse return;
    if (points.truth("ignoreTerrain") or !points.value("areaType").is("Land")) return;
    const single = try p.behavior("CreateTowerModel");
    const make = single orelse try p.behavior("CreateTypedTowerModel") orelse return;
    const keys: []const Text = if (single != null) &.{"tower"} else &.{ "crushingTower", "boomTower", "coldTower", "energyTower" };
    var options = out.array(a);
    var category: i32 = 0;
    for (keys) |key| {
        const t = try make.child(key) orelse return;
        const id = try t.text("baseId");
        if (!src.has(id, "Sentry") and !src.ends(id, "SunAvatarMini") and !src.eq(id, "DruidParagonTree")) return;
        if (try t.behavior("CreditPopsToParentTowerModel") == null) return;
        const expire = try t.behavior("TowerExpireModel") orelse return;
        if (expire.truth("expireOnRoundComplete") or expire.truth("rounds")) return;
        const child = try resolve.profile(a, try c.tower(t));
        if (out.truth(child.get("additional")) or try child.value(i32, "animationOffsetFrames", 0) > 0) return;
        var death = Node{};
        if (try t.behavior("CreateProjectileOnTowerDestroyModel")) |trigger| {
            const e = try trigger.require("emissionModel");
            if (!e.is("SingleEmissionModel") or (try trigger.values("conditions")).len != 0) return;
            var payload = try c.projectile(try trigger.require("projectileModel"), 0);
            try out.put(a, &payload, "emission", e.kind());
            death = try @import("projectile.zig").resolve(a, payload, 0);
        }
        try out.add(a, &options, .{ .name = t.name(), .inheritRotation = single == null or make.truth("useProjectileRotation"), .positionAtTarget = single != null and make.truth("positionAtTarget"), .height = if (single != null) try make.number("height") else 0, .lifespan = try expire.frames("lifespan"), .attack = child, .expiry = death });
        category = try t.int("towerSet");
    }
    try out.put(a, row, "sentry", .{
        .options = options,
        .start = points.value("minDistance"),
        .end = points.value("maxDistance"),
        .spacing = points.value("pointDistance"),
        .radius = points.value("targetRadius"),
        .ideal = points.value("idealDistanceWithinTrack"),
        .category = category,
        .inherit = single != null and make.truth("useParentTargetPriority"),
    });
    if (try p.behavior("InstantModel") != null and single != null and make.truth("positionAtTarget")) try out.put(a, row, "atTarget", true);
}

pub fn ward(c: *const Compiler, attack: Record, p: Record, limit: Record, row: *Node) !void {
    if (!limit.value("baseSubTowerId").is("NaturesWardTotem")) return;
    const create = try p.behavior("CreateTowerModel") orelse return;
    const t = try create.require("tower");
    if (!create.truth("positionAtTarget") or !t.value("baseId").is(try limit.text("baseSubTowerId"))) return;
    const expire = try t.behavior("TowerExpireModel") orelse return;
    var scale = [_]f32{ -1, -1 };
    var radius: f32 = 0;
    var it = try t.list();
    while (try it.next()) |q| {
        if (!q.is("SlowBloonsZoneModel")) continue;
        if (!q.value("bloonTag").is("Moabs") or !q.value("mutationId").is("ObynGreenfoot-Totem-Slow")) return;
        if (radius != 0 and radius != try q.number("zoneRadius")) return;
        radius = try q.number("zoneRadius");
        scale[@intFromBool(q.truth("inclusive"))] = try q.number("speedScale");
    }
    if (scale[0] < 0 or scale[1] < 0) return;
    try out.extend(c.a, row, .{
        .atTarget = true,
        .collidable = false,
        .ward = .{
            .duration = try expire.frames("lifespan"),
            .limit = @as(i32, @intFromFloat(try limit.number("maxNumberOfSubTowers"))),
            .retry = attack.value("framesBeforeRetarget"),
            .radius = radius,
            .normal = scale[0],
            .moab = scale[1],
        },
    });
}

pub fn carrier(c: *const Compiler, w: Record, p: Record, limit: Record, row: *Node) !void {
    const create = try p.behavior("CreateTowerModel") orelse return;
    const travel = try p.behavior("TravelStraitModel") orelse return;
    if (travel.truth("speed") or !w.truth("fireWithoutTarget") or w.truth("startInCooldown")) return;
    const child = try create.child("tower") orelse return;
    if (try child.behavior("AirUnitModel") == null or !child.value("baseId").is(try limit.text("baseSubTowerId"))) return;
    var model = try c.tower(child);
    if (!model.get("traits").has("air")) return;
    try out.put(c.a, &model, "blockSelling", false);
    try out.put(c.a, row, "carrier", .{
        .name = child.value("baseId"),
        .height = create.value("height"),
        .range = model.get("range"),
        .attack = try resolve.profile(c.a, model),
        .interval = @as(i32, @intFromFloat(@import("../catalog/model.zig").roundEven(try w.number("rate") * 60))),
        .count = @as(i32, @intFromFloat(try limit.number("maxNumberOfSubTowers"))),
        .reset = try child.behavior("TowerExpireOnParentUpgradedModel") != null,
    });
}
