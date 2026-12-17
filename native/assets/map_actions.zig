//! Resolve Unity references while the local scene is available. Unity-only
//! animation, sound and achievement events have no simulation action list.
const std = @import("std");
const data = @import("data.zig");
const src = @import("source.zig");
const scene = @import("scene.zig");
const out = @import("output.zig");
const Map = scene.Map;
const Node = out.Node;
const Text = out.Text;
const eq = src.eq;
const id = data.id;
const flag = data.truth;

pub fn handles(name: Text) bool {
    const names = [_]Text{
        "CreateTowerAction",                 "IncrementCaveMonkeyHitsAction",              "OnProjectileHitTrigger",           "EncryptedTrigger",
        "MapGizmo",                          "TrickyTracksTrainController",                "TrickyTracksTrainSender",          "WorkshopPowerCore",
        "WorkshopReverseMotor",              "GizmoTimeDisplay",                           "MapMods",                          "DarkDungeonsStatue",
        "DarkDungeonsStatueActiveTrigger",   "DarkDungeonsFireTriggerAction",              "EmitProjectileAction",             "ChangeEmitProjectileAction",
        "ChangeSimTimeElapsedTriggerAction", "BloonsPoppedTrigger",                        "GiveBloonchipperPetAction",        "MovingPlatformAction",
        "RotateAreaAction",                  "LinearRoundBasedCost",                       "RegenRemovable",                   "SetRegenRemovableActiveAction",
        "RepeatableTrigger",                 "OnMapLoadedWithActiveRegenRemovableTrigger", "SuspendTowersOnAreaAction",        "PriceAreaBuff",
        "PierceAreaBuff",                    "RateAreaBuff",                               "RangeAreaBuff",                    "DamageAreaBuff",
        "DamageTypeAreaBuff",                "CamoDetectAreaBuff",                         "HeroXpAreaBuff",                   "AbilityCooldownAreaBuff",
        "CustomMushroomGrottoRemoveable",    "EnablePathTargetZoneAction",                 "ShipCaptureController",            "LivesLowerThanTrigger",
        "ApplyTowerFreeze",                  "ReverseModeTrigger",                         "TowerPlacedTrigger",               "TowerInAreaTrigger",
        "SimTimeElapsedTrigger",             "LeakPoint",                                  "Splitter",                         "AlternateRoundMultiPathSplitter",
        "MoabOnlySplitter",                  "RulePrimeNumberRound",                       "RuleSplitter",                     "BloonTagSplitter",
        "ToggleSplitter",                    "ToggleSplitterAction",                       "PreBloonSpawnTrigger",             "PathActiveAction",
        "HideObjectOnRemoveableSold",        "ShowObjectOnRoundRemoveableStarted",         "PlaySoundOnRemoveableSold",        "PlayAnimationOnRemoveableSold",
        "PlayEffectOnRemoveableSold",        "CreateObjectOnRemoveableSold",               "CandyFallsOompaChecker",           "MapActions",
        "CycleAnimationsAction",             "Removeable",                                 "RoundRemoveable",                  "MapEvent",
        "RemoveableSoldTrigger",             "StartMapTrigger",                            "OnMapCreatedTrigger",              "CreateAreaAction",
        "CreateAreasAction",                 "DestroyAreaAction",                          "DestroyAreasAction",               "TriggerMapActionsAction",
        "SellRemoveableAction",              "RemovableActiveAction",                      "MapEventActiveAction",             "AfterRoundTrigger",
        "StartRoundTrigger",                 "CycleAreasAction",                           "SetAreaActiveAction",              "InteractableClick",
        "InteractableClickTrigger",          "InteractableClickSequence",                  "InteractableClickSequenceTrigger", "RuleBossBloon",
        "AdoraSunGodDarkMapTrigger",         "SellRegenRemovableAction",
    };
    for (names) |key| if (eq(key, name)) return true;
    return false;
}

pub fn buffs(m: *Map, row: Node) !Node {
    var result = out.object();
    for (try row.items("buffs")) |ref| {
        const key = try id(ref);
        const item = try m.scene.get(key);
        const kind = m.scene.kind(key);
        const allowed = try item.str("filterInTowerSets");
        if (allowed.len != 0 and !eq(allowed, "Hero")) try m.issue("Area tower class");
        if (eq(allowed, "Hero")) try out.put(m.a, &result, "hero", true);
        if (eq(kind, "CamoDetectAreaBuff")) try out.put(m.a, &result, "camo", true) else if (eq(kind, "DamageTypeAreaBuff")) {
            if (!item.get("damageType").is("Normal")) try m.issue("Area damage type");
            try out.put(m.a, &result, "normal", true);
        } else if (eq(kind, "DamageAreaBuff")) try out.put(m.a, &result, "damage", try item.read(f32, "increase")) else if (eq(kind, "PierceAreaBuff")) try out.put(m.a, &result, "pierce", try item.read(f32, "pierce")) else {
            const field: Text = if (eq(kind, "RangeAreaBuff")) "range" else if (eq(kind, "PriceAreaBuff")) "discount" else if (eq(kind, "RateAreaBuff")) "rate" else if (eq(kind, "HeroXpAreaBuff")) "xp" else if (eq(kind, "AbilityCooldownAreaBuff")) "cooldown" else {
                try m.issue(kind);
                continue;
            };
            try out.put(m.a, &result, field, try item.read(f32, "multiplier"));
        }
    }
    return result;
}
pub fn beneath(m: *const Map, key: i64, root: i64) !bool {
    var t = try m.transform(key);
    for (0..256) |_| {
        if (t == root) return true;
        if (t == 0) return false;
        t = try id((try m.scene.get(t)).get("m_Father"));
    }
    return error.InvalidHierarchy;
}

fn obstacle(m: *Map, key: i64, list: *Node) !void {
    const a = m.a;
    const row = try m.scene.get(key);
    const t = try m.transform(key);
    const xyz = try m.world(t, null);
    const position = @import("../core/track.zig").Vec{ .x = xyz[0], .y = -xyz[2] };
    const subject = try id(row.get("removeableObject"));
    const name = try std.fmt.allocPrint(a, "{s}Model_{s}", .{ m.scene.kind(key), try m.objectName(if (subject == 0) key else subject) });
    var regions = out.array(a);
    // Removeable.Def (182b3f0) links every area on or under this component.
    for (m.rows.items) |k| {
        const index = m.area_index.get(k) orelse continue;
        if (try beneath(m, k, t)) try out.add(a, &regions, index);
    }
    if (!regions.nonempty()) try m.issue("Missing removable area");
    const active = try flag(row, "isActive");
    const price = try row.read(u32, "removealCost");
    const kind = try row.read(u32, "defaultTerrianType");
    if (kind >= scene.area_types.len) return error.UnknownAreaType;
    const path_id = try row.value(Text, "modPathId", "");
    if (path_id.len > 0 and (!row.get("modPathBloonInvulnerabilitySet").is("false") or !row.get("modPathMoabInvulnerabilitySet").is("false"))) try m.issue("Path mutation");
    if (active) try out.add(a, &m.obstacles, .{ .id = key, .name = name, .price = price, .x = position.x, .y = position.y });
    try out.add(a, list, .{
        .id = key,
        .name = name,
        .position = position,
        .pathID = path_id,
        .resetScale = row.get("modPathMoabScale").is("1"),
        .active = active,
        .last = eq(m.scene.kind(key), "CustomMushroomGrottoRemoveable"),
        .price = price,
        .regions = regions,
        .destroy = try flag(row, "destroyArea"),
        .replacement = scene.area_types[kind],
        .increases = try flag(row, "useRemovealCostIncreaseModifier"),
        .increment = try row.read(f32, "removealCostIncreaseModifier"),
        .stacked = try flag(row, "denySellIfStackedTowers"),
        .rounds = try row.value(u32, "durationRounds", 0),
        .reward = try row.value(u32, "cashReward", 0),
    });
}

// The simulation receives a single signal for a completed Unity sequence
// (InteractableClickSequenceTrigger.SeqComplete, 12c3900). It has no
// simulation-side list of individual touches.
fn control(m: *Map, ref: i64, sequence: bool, cooldown: u32) !void {
    for (try m.controls.list()) |q| if (try q.read(i64, "id") == ref) return;
    const enabled = std.mem.findScalar(i64, m.rows.items, ref) != null;
    const pos = scene.project(try m.world(try m.transform(ref), null));
    try out.add(m.a, &m.controls, .{
        .id = ref,
        .name = try m.objectName(ref),
        .x = pos.x,
        .y = pos.y,
        .kind = @as(Text, if (sequence) "sequence" else "click"),
        .price = 0,
        .canUse = enabled,
        .offlineOnly = true,
        .cooldown = cooldown,
    });
}
fn interactableClick(m: *Map, row: Node, sequence: bool) !i64 {
    const ref = try id(row.get(if (sequence) "interactableClickSequence" else "interactableClick"));
    const seconds = try row.value(f32, "cooldownDuration", 0);
    try control(m, ref, sequence, @intFromFloat(seconds * 60));
    return ref;
}

fn regenName(m: *Map, key: i64) !Text {
    const subject = try id((try m.scene.get(key)).get("regenRemovableObject"));
    return std.fmt.allocPrint(m.a, "RegenRemovableModel_{s}", .{try m.objectName(if (subject == 0) key else subject)});
}

// SellRegenRemovableAction.PerformAction (12cd5a0) selects the first
// matching model name. Resolve it once, including forward references.
fn regenTarget(m: *Map, row: Node) !?i64 {
    const name = if (row.has("regenRemovableName")) try row.str("regenRemovableName") else try regenName(m, try id(row.get("regenRemovable")));
    for (m.rows.items) |key| {
        if (eq(m.scene.kind(key), "RegenRemovable") and eq(try regenName(m, key), name)) return key;
    }
    return null;
}

fn regen(m: *Map, key: i64, list: *Node) !void {
    const row = try m.scene.get(key);
    const name = try regenName(m, key);
    const cost = try id(row.get("costFormula"));
    const formula = if (cost == 0) Node{} else try m.scene.get(cost);
    if (cost != 0 and !eq(m.scene.kind(cost), "LinearRoundBasedCost")) try m.issue("Removable cost formula");
    // RegenRemovable.GetCenterPoint (182ade0) adds the first child
    // polygon's local mean to the parent position, before swapping Y/Z.
    const t = try m.transform(key);
    const child = for (m.rows.items) |k| {
        if (eq(m.scene.kind(k), "Area") and try beneath(m, k, t)) break k;
    } else return error.MissingRegenArea;
    const region = m.area_index.get(child) orelse return error.MissingRegenArea;
    const polygons = try (try m.scene.get(child)).items("polygons");
    if (polygons.len == 0) return error.MissingRegenArea;
    const points = try polygons[0].items("points");
    var mean = @import("../core/track.zig").Vec{};
    for (points) |p| mean = mean.add(.{ .x = try p.read(f32, "x"), .y = try p.read(f32, "z") });
    if (points.len != 0) mean = mean.scaled(1 / @as(f32, @floatFromInt(points.len)));
    const xyz = try m.world(t, null);
    const pos = [2]f32{ xyz[0] + mean.x, -(xyz[2] + mean.y) };
    const active = try flag(row, "isActive");
    const price = if (cost == 0) 0 else @as(u32, @intFromFloat(try formula.read(f32, "baseCost")));
    if (active) try out.add(m.a, &m.obstacles, .{ .id = key, .name = name, .price = price, .x = pos[0], .y = pos[1], .offlineOnly = true });
    try out.add(m.a, list, .{
        .id = key,
        .name = name,
        .position = pos,
        .active = active,
        .price = price,
        .regions = .{region},
        .destroy = true,
        .increases = false,
        .increment = 0,
        .stacked = false,
        .regen = .{ .deactivate = try flag(row, "setInactiveOnRemoved"), .first = try formula.value(u32, "firstRoundForIncrease", 0), .step = try formula.value(u32, "roundsBetweenIncreases", 1), .amount = try formula.value(f32, "costIncrease", 0) },
    });
}
fn trigger(m: *Map, key: i64, list: *Node) !void {
    const kind = m.scene.kind(key);
    const row = try m.scene.get(key);
    if (eq(kind, "InteractableClickTrigger") or eq(kind, "InteractableClickSequenceTrigger")) {
        const ref = try interactableClick(m, row, eq(kind, "InteractableClickSequenceTrigger"));
        try out.add(m.a, list, .{ .kind = "click", .object = ref });
    } else if (eq(kind, "AdoraSunGodDarkMapTrigger")) {
        // The TCBOO transition belongs to the temple. This trigger also
        // requires the transformed Adora to be inside her own radius.
        try out.add(m.a, list, .{ .kind = "tower", .tower = "Adora", .tcboo = true });
    } else if (eq(kind, "TowerPlacedTrigger") or eq(kind, "TowerInAreaTrigger")) {
        const gate = row.get("mutatorIds");
        if (gate.nonempty() and !try gate.hasString("TCBOO")) try m.issue("Tower mutator gate");
        try out.add(m.a, list, .{
            .kind = "tower",
            .tcboo = gate.nonempty(),
            .tower = try row.str("towerId"),
            .tiers = row.get("tiers"),
            .area = if (row.has("area")) try zone(m, row.get("area")) else null,
        });
    } else if (eq(kind, "LivesLowerThanTrigger")) {
        try out.add(m.a, list, .{ .kind = "lives", .relative = try flag(row, "usePercent"), .threshold = if (try flag(row, "usePercent")) try row.read(f32, "percent") else try row.read(f32, "lives") });
    } else if (eq(kind, "ReverseModeTrigger")) {
        try out.add(m.a, list, .{ .kind = "reverse" });
    } else if (eq(kind, "OnProjectileHitTrigger") or eq(kind, "EncryptedTrigger")) {
        try out.add(m.a, list, .{ .kind = @as(Text, if (eq(kind, "EncryptedTrigger")) "crypt" else "chip") });
    } else if (eq(kind, "BloonsPoppedTrigger")) {
        const xyz = try @import("map_emissions.zig").position(m, row);
        try out.add(m.a, list, .{ .kind = "pops", .center = xyz[0..2].*, .threshold = try row.read(f32, "radius"), .round = try row.read(u32, "requiredBloons"), .period = @as(u32, @intFromFloat(try row.read(f32, "cooldown") * 60)) });
    } else if (eq(kind, "SimTimeElapsedTrigger")) {
        const frames = try row.read(f32, "time") * 60;
        try out.add(m.a, list, .{ .kind = "elapsed", .period = @as(u32, @intFromFloat(frames)) });
    } else if (eq(kind, "PreBloonSpawnTrigger")) {
        const tag = row.get("bloonTag");
        if (!tag.is("Boss") and !tag.is("Moabs")) try m.issue("Unknown path tag");
        try out.add(m.a, list, .{ .kind = @as(Text, if (tag.is("Moabs")) "moab" else "boss") });
    } else if (eq(kind, "RemoveableSoldTrigger")) {
        try out.add(m.a, list, .{ .kind = "sold", .object = try id(row.get("removeable")) });
    } else if (eq(kind, "RepeatableTrigger")) {
        try out.add(m.a, list, .{ .kind = "sold", .object = try id(row.get("triggeredBy")) });
    } else if (eq(kind, "OnMapLoadedWithActiveRegenRemovableTrigger")) {
        // Only used to restore a real in-game save. A fresh solo match
        // has no loaded state, and a simulation fork copies event progress.
        try out.add(m.a, list, .{ .kind = "loaded" });
    } else if (eq(kind, "OnMapCreatedTrigger") or eq(kind, "StartMapTrigger")) {
        try out.add(m.a, list, .{ .kind = "created" });
    } else if (eq(kind, "AfterRoundTrigger") or eq(kind, "StartRoundTrigger")) {
        try out.add(m.a, list, .{
            .kind = @as(Text, if (eq(kind, "AfterRoundTrigger")) "after" else "start"),
            .round = try row.read(u32, "round"),
            .period = try row.read(u32, "everyNthRound"),
            .relative = try flag(row, "countFromStartRound"),
            .catchUp = try flag(row, "triggerOnceIfRoundMissed"),
            .prime = try flag(row, "usePrimeNumbers"),
        });
    } else try m.issue(kind);
}

fn zone(m: *Map, ref: Node) !u32 {
    return m.area_index.get(try id(ref)) orelse {
        try m.issue("Missing event area");
        return 0;
    };
}

fn pathAction(m: *Map, list: *Node, ref: Node, enabled: bool) !void {
    const name = try m.objectName(try id(ref));
    try out.add(m.a, list, .{ .kind = "path", .path = name, .enabled = enabled });
}

fn curve(m: *Map, raw: Node) !Node {
    for (try raw.items("m_Curve")) |k| if (try k.value(u32, "weightedMode", 0) != 0) try m.issue("Weighted clip");
    return raw.get("m_Curve");
}
fn motion(m: *Map, row: Node, list: *Node, rotate: bool) !void {
    const index = (try m.motions.list()).len;
    var regions = out.array(m.a);
    if (rotate) {
        const source = try m.scene.get(try id(row.get("area")));
        const pivot = try id(source.get("pivotPoint"));
        try out.add(m.a, &regions, try zone(m, row.get("area")));
        try out.add(m.a, &m.motions, .{ .regions = regions, .pivot = scene.project(try m.world(pivot, null)), .rotation = try row.read(f32, "rotation"), .duration = try row.read(f32, "duration") });
    } else {
        for (try row.items("areasToMove")) |ref| try out.add(m.a, &regions, try zone(m, ref));
        try out.add(m.a, &m.motions, .{
            .regions = regions,
            .order = row.get("triggerNumToStateNum"),
            .times = row.get("stateTimes"),
            .initial = row.get("startingState"),
            .x = try curve(m, row.get("xPosCurve")),
            .z = try curve(m, row.get("zPosCurve")),
            .yaw = try curve(m, row.get("yRotCurve")),
        });
    }
    try out.add(m.a, list, .{ .kind = "motion", .target = index });
}
fn actions(m: *Map, row: Node, list: *Node, depth: u8) anyerror!void {
    if (depth >= 16) return error.MapActionCycle;
    for (try row.items("actions")) |ref| {
        const key = try id(ref);
        const kind = m.scene.kind(key);
        const data_row = try m.scene.get(key);
        if (eq(kind, "TriggerMapActionsAction")) {
            const group = try m.scene.get(try id(data_row.get("mapActions")));
            try actions(m, group, list, depth + 1);
        } else if (eq(kind, "CreateAreaAction") or eq(kind, "DestroyAreaAction") or eq(kind, "SetAreaActiveAction")) {
            const visible = eq(kind, "CreateAreaAction") or try flag(data_row, "isActive");
            try out.add(m.a, list, .{ .kind = "area", .target = try zone(m, data_row.get("area")), .enabled = visible });
        } else if (eq(kind, "CreateAreasAction") or eq(kind, "DestroyAreasAction")) {
            for (try data_row.items("areas")) |area| try out.add(m.a, list, .{ .kind = "area", .target = try zone(m, area), .enabled = eq(kind, "CreateAreasAction") });
        } else if (eq(kind, "RemovableActiveAction") or eq(kind, "SellRemoveableAction")) {
            try out.add(m.a, list, .{
                .kind = @as(Text, if (eq(kind, "RemovableActiveAction")) "active" else "sell"),
                .target = try id(data_row.get("removeable")),
                .enabled = try flag(data_row, "setActiveToo"),
            });
        } else if (eq(kind, "PathActiveAction")) {
            try pathAction(m, list, data_row.get("path"), try flag(data_row, "setActiveToo"));
        } else if (eq(kind, "ToggleSplitterAction")) {
            for (try data_row.items("pathsToActivate")) |path| try pathAction(m, list, path, true);
            for (try data_row.items("pathsToDeactivate")) |path| try pathAction(m, list, path, false);
        } else if (eq(kind, "MapEventActiveAction")) {
            const event = try m.scene.get(try id(data_row.get("mapEvent")));
            if (!event.get("actions").nonempty()) continue;
            try out.add(m.a, list, .{ .kind = "event", .target = try id(data_row.get("mapEvent")), .enabled = try flag(data_row, "setToActive") });
        } else if (eq(kind, "CreateTowerAction")) {
            try out.add(m.a, list, .{ .kind = "summon" });
        } else if (eq(kind, "IncrementCaveMonkeyHitsAction")) {
            continue; // Account achievement. No effect on the local match.
        } else if (eq(kind, "DarkDungeonsFireTriggerAction")) {
            try out.add(m.a, list, .{ .kind = "flame", .target = try data_row.read(u32, "fire"), .period = @as(u32, @intFromFloat(try data_row.read(f32, "activationDuration") * 60)) });
        } else if (eq(kind, "EmitProjectileAction") or eq(kind, "ChangeEmitProjectileAction")) {
            try @import("map_emissions.zig").action(m, data_row, list, eq(kind, "ChangeEmitProjectileAction"));
        } else if (eq(kind, "ChangeSimTimeElapsedTriggerAction")) {
            try out.add(m.a, list, .{ .kind = "reduce", .target = try id(data_row.get("mapEvent")), .period = @as(u32, @intFromFloat(try data_row.read(f32, "timeReduction") * 60)) });
        } else if (eq(kind, "MovingPlatformAction") or eq(kind, "RotateAreaAction")) {
            try motion(m, data_row, list, eq(kind, "RotateAreaAction"));
        } else if (eq(kind, "SellRegenRemovableAction")) {
            if (try regenTarget(m, data_row)) |target| try out.add(m.a, list, .{ .kind = "sell", .target = target });
        } else if (eq(kind, "SetRegenRemovableActiveAction")) {
            try out.add(m.a, list, .{ .kind = "active", .target = try id(data_row.get("regenRemovable")), .enabled = try flag(data_row, "isActive") });
        } else if (eq(kind, "SuspendTowersOnAreaAction")) {
            try out.add(m.a, list, .{ .kind = "pause", .target = try zone(m, data_row.get("area")), .enabled = !try flag(data_row, "isUnsuspendAction") });
        } else if (eq(kind, "EnablePathTargetZoneAction")) {
            const xyz = try m.world(try m.transform(key), null);
            try out.add(m.a, list, .{ .kind = "zone", .center = scene.project(xyz), .radius = try data_row.read(f32, "range"), .enabled = !try flag(data_row, "disablePath"), .initial = try flag(data_row, "enableOnInit") });
        } else if (eq(kind, "CycleAreasAction")) {
            var areas = out.array(m.a);
            for (try data_row.items("areas")) |area| try out.add(m.a, &areas, try zone(m, area));
            try out.add(m.a, list, .{
                .kind = "cycle",
                .regions = areas,
                .enabled = !try flag(data_row, "invert"),
                .relative = try flag(data_row, "fromStartingRound"),
                .period = @max(1, try data_row.read(u32, "roundsPerRotate")),
            });
        } else try m.issue(kind);
    }
}

// Unity actions can unlock another simulation control. Keep those gates,
// omitting sound and animation triggers that never affect gameplay.
fn unlock(m: *Map, row: Node, list: *Node) !void {
    for (try row.items("unityActions")) |ref| {
        const key = try id(ref);
        if (!eq(m.scene.kind(key), "EnableGameObjectAction")) continue;
        const event = try m.scene.get(key);
        for (try event.items("gameObjects")) |obj| {
            const game_object = try id(obj);
            if (game_object == 0) continue;
            for (m.controls.v.array.items) |*value| {
                const control_row = Node{ .v = value.* };
                const k = try control_row.read(i64, "id");
                if (!eq(m.scene.kind(k), "InteractableClick")) continue;
                if (try id((try m.scene.get(k)).get("m_GameObject")) != game_object) continue;
                const enabled = try flag(event, "turnOn");
                // The cave door is serialized active underneath the debris.
                // A one-shot unlock grants access after all prerequisites.
                // Repeatable cooldowns instead keep the scene's initial state.
                if (enabled and try flag(row, "oneTimeEvent") and try flag(row, "allTriggersRequired")) {
                    try value.object.put(m.a, "canUse", .{ .bool = false });
                }
                try out.add(m.a, list, .{ .kind = "control", .target = k, .enabled = enabled });
            }
        }
    }
}
pub fn compile(m: *Map) !Node {
    var list = out.array(m.a);
    var events = out.array(m.a);
    var freeze = Node{};
    var power = Node{};
    // Disabled click targets are absent from the active scene walk.
    // Resolve trigger references first, including those activated later.
    for (m.rows.items) |key| {
        if (!eq(m.scene.kind(key), "MapEvent")) continue;
        const event = try m.scene.get(key);
        if (!event.get("actions").nonempty()) continue;
        for (try event.items("triggers")) |ref| {
            const k = try id(ref);
            const kind = m.scene.kind(k);
            const sequence = eq(kind, "InteractableClickSequenceTrigger");
            if (sequence or eq(kind, "InteractableClickTrigger")) _ = try interactableClick(m, try m.scene.get(k), sequence);
        }
    }
    for (m.rows.items) |key| {
        const kind = m.scene.kind(key);
        if (eq(kind, "CreateTowerAction")) {
            if (power.exists()) return error.MultipleMapTowers;
            power = try @import("map_towers.zig").compile(m, try m.scene.get(key));
        } else if (eq(kind, "MapGizmo")) {
            try @import("map_devices.zig").compile(m, key);
        } else if (eq(kind, "MapMods")) {
            m.speed = try (try m.scene.get(key)).read(f32, "bloonSpeed");
        } else if (eq(kind, "RegenRemovable")) {
            try regen(m, key, &list);
        } else if (eq(kind, "ApplyTowerFreeze")) {
            const r = try m.scene.get(key);
            freeze = try out.node(m.a, .{ .period = try r.read(u32, "stunFrequencyRounds"), .duration = try r.read(u32, "stunDurationRounds"), .ignore = try scene.csv(m.a, try r.str("ignoreList")) });
        } else if (eq(kind, "ShipCaptureController")) {
            const r = try m.scene.get(key);
            var steps = out.array(m.a);
            for ([_]Text{ "leftPaths", "rightPaths" }, 0..) |field, i| for (try r.items(field)) |ref| {
                try out.add(m.a, &steps, .{ .kind = "ship", .path = try m.objectName(try id(ref)), .enabled = i == 0 });
            };
            try out.add(m.a, &events, .{ .id = key, .once = false, .all = false, .active = true, .triggers = .{.{ .kind = "start", .round = 1, .period = 1 }}, .steps = steps });
        } else if (eq(kind, "Removeable") or eq(kind, "RoundRemoveable") or eq(kind, "CustomMushroomGrottoRemoveable")) {
            try obstacle(m, key, &list);
        } else if (eq(kind, "MapEvent")) {
            const row = try m.scene.get(key);
            var triggers = out.array(m.a);
            var steps = out.array(m.a);
            try unlock(m, row, &steps);
            if (!row.get("actions").nonempty() and !steps.nonempty()) continue;
            for (try row.items("triggers")) |ref| try trigger(m, try id(ref), &triggers);
            try actions(m, row, &steps, 0);
            if (!steps.nonempty()) continue;
            try out.add(m.a, &events, .{ .id = key, .once = try flag(row, "oneTimeEvent"), .all = try flag(row, "allTriggersRequired"), .active = !try flag(row, "inactiveByDefault"), .triggers = triggers, .steps = steps });
        }
    }
    if (!list.nonempty() and !events.nonempty() and !freeze.exists() and !m.gizmos.nonempty() and m.speed == 1) return .{};
    return out.node(m.a, .{ .obstacles = list, .events = events, .controls = m.controls, .freeze = freeze, .motions = m.motions, .shots = m.shots, .gizmos = m.gizmos, .speed = m.speed, .power = power });
}
