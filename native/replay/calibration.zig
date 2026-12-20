//! Replay BloonsAgent decisions with IDs scoped to the recording.
//! Raw observer events are independent evidence. They never seed the world.
const std = @import("std");
const carrier = @import("../towers/air/carrier.zig");
const Leashed = @import("../sim/binding.zig").Leashed;
const wards = @import("../towers/abilities/ward.zig");
const sentry = @import("../towers/sentry.zig");
const Phoenix = @import("../towers/subtower.zig").Phoenix;
const sim = @import("../sim/match.zig");
const ingest = @import("../ingest.zig");
const evidence = @import("evidence.zig");
const masks = @import("calibration_masks.zig");
const Labels = @import("../offline/rollout.zig").Labels;
const View = @import("../actions/decisions.zig").View;
const Selection = struct { index: u32, idle: u32 = 0 };
const Decision = @import("../actions/command.zig").Decision;
const digest = @import("../ingest/digest.zig").digest;
const out = @import("../assets/output.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Text = []const u8;
const Node = ingest.Node;

const reference = @import("reference.zig");
const Report = struct {
    rngBoundaries: usize,
    level: reference.Level,
    continuity: bool,
    decisions: usize,
    tickDeltas: []const i64,
    phase: sim.Phase,
    rounds: []const evidence.Report,
    source: Text,
};

fn binding(a: Allocator, metadata: Text, trace: Node) !Text {
    const meta = try (try ingest.parse(a, metadata)).need("meta");
    const live = try trace.need("meta");
    const private = live.get("backend").is("popcount-headless-v1");
    if (meta.has("boss") or live.has("boss")) {
        if (!private or !meta.has("boss") or !live.has("boss") or
            !std.mem.eql(u8, try digest(a, meta.get("boss")), try digest(a, live.get("boss"))))
            return error.TraceBinding;
    }
    if (meta.has("probe") or live.has("probe")) {
        const Probe = @import("../core/probe.zig").Probe;
        if (!private or !meta.has("probe") or !live.has("probe") or
            !std.meta.eql(try Probe.parse(meta.get("probe")), try Probe.parse(live.get("probe"))))
            return error.TraceBinding;
    }
    if (try trace.read(u32, "schema") != 1 or !(private or live.get("backend").is("bloons-agent"))) return error.ExpectedLiveTrace;
    const local = meta.get("patchSource").is("local") and meta.has("sources");
    if (local or private) {
        for ([_]Text{ "source", "patch", "revision", "map", "mode", "difficulty", "customMapCode" }) |key| {
            if (!std.mem.eql(u8, try digest(a, meta.get(key)), try digest(a, live.get(key)))) return error.TraceBinding;
        }
        if (!private) return "popcount-catalog";
        // Private simulation has an exact seed and no idle UI clock drift.
        // Imported catalogs must belong to the same observer capture.
        if ((try live.str("session")).len == 0 or (try live.str("captureHash")).len != 64 or
            !std.mem.eql(u8, try digest(a, meta.get("hero")), try digest(a, live.get("hero")))) return error.TraceBinding;
        if (local) {
            if ((try live.read(i32, "seed")) != try meta.read(i32, "seed")) return error.TraceBinding;
        } else if (!live.get("captureHash").is(try meta.str("captureHash"))) return error.TraceBinding;
        return "popcount-headless-v1";
    }
    var expected = try out.copy(a, meta);
    out.remove(&expected, "captureHash");
    out.remove(&expected, "modelsHash");
    try out.put(a, &expected, "backend", "bloons-agent");
    if (!std.mem.eql(u8, try digest(a, expected), try digest(a, live))) return error.TraceBinding;
    return "bloons-agent";
}

fn check(field: Text, actual: anytype, expected: @TypeOf(actual)) !void {
    if (!std.meta.eql(actual, expected)) {
        std.log.err("{s}: simulated {any}, observed {any}", .{ field, actual, expected });
        return error.BoundaryMismatch;
    }
}

// Bind only the opaque actor identifier, just as for a purchase. No
// counters, positions or timing from the recording enter the simulation.
fn bindPhoenix(a: Allocator, m: *const sim.Match, ids: *evidence.Ids, after: Node) !void {
    for (try after.items("towers")) |row| {
        if (!row.get("model").is(Phoenix.name)) {
            const raw = try row.read(i64, "id");
            if (ids.contains(raw)) continue;
            var match: ?i64 = null;
            for (m.abilities.children.items) |c| {
                const bird = c.phoenix orelse continue;
                if (c.pending or !row.get("model").is(bird.model_name)) continue;
                const key = bird.key(c.owner);
                var bound = ids.valueIterator();
                while (bound.next()) |other| {
                    if (other.* == key) break;
                } else {
                    if (match != null) return error.AmbiguousPhoenix;
                    match = key;
                }
            }
            if (match) |key| try ids.put(a, raw, key);
            continue;
        }
        const id = try row.read(i64, "id");
        if (ids.contains(id)) continue;
        var child: ?i64 = null;
        for (m.towers.items) |*t| {
            if (!Phoenix.applies(m.profile(t))) continue;
            if (child != null) return error.AmbiguousPhoenix;
            child = Phoenix.id(t.id);
        }
        try ids.put(a, id, child orelse return error.MissingPhoenix);
    }
}

fn checkPhoenix(a: Allocator, m: *const sim.Match, key: i64, row: Node) !void {
    for (m.towers.items) |*t| {
        const bird = if (Phoenix.find(m, key)) |live| blk: {
            if (live.owner != t.id) continue;
            break :blk live.phoenix.?;
        } else if (Phoenix.id(t.id) == key) t.phoenix orelse return error.MissingPhoenix else continue;
        const child = @import("observe.zig").phoenixTower(m, t, bird);
        if (!row.get("tower").is(child.tower) or !row.get("model").is(child.model)) return error.TowerModelMismatch;
        if (!row.get("target").is(if (child.target) |mode| @tagName(mode) else "None")) return error.TargetModeMismatch;
        try masks.checkChildTargets(row, child.targets);
        try check("tiers", child.tiers, try row.get("tiers").decode(a, [3]u32));
        inline for (.{ "owner", "damageDealt", "pops", "range", "camo", "cashEarned", "canSell", "worth", "sellFor" }) |field| {
            const value = @field(child, field);
            try check(field, value, try row.read(@TypeOf(value), field));
        }
        inline for (.{ "x", "y" }) |field| {
            if (@abs(@as(f64, @field(child, field)) - try row.read(f64, field)) >= 0.01) return error.PositionMismatch;
        }
        return;
    }
    return error.MissingPhoenix;
}

fn checkChild(a: Allocator, m: *const sim.Match, row: Node, name: Text, unit: anytype, id: u32, mode: @import("../catalog/model.zig").Target) !void {
    const attack = m.world.?.attack(id);
    if (!row.get("model").is(name) or !row.get("tower").is(name)) return error.TowerModelMismatch;
    try check("owner", m.data().player, try row.read(i64, "owner"));
    try check("tiers", [3]u32{ 0, 0, 0 }, try row.get("tiers").decode(a, [3]u32));
    try check("damageDealt", unit.damage, try row.read(u64, "damageDealt"));
    try check("pops", unit.pops, try row.read(u64, "pops"));
    try check("x", unit.pos.x, try row.read(f32, "x"));
    try check("y", unit.pos.y, try row.read(f32, "y"));
    try check("range", if (comptime @hasField(@TypeOf(unit.*), "range")) unit.range else attack.reach, try row.read(f32, "range"));
    try check("camo", attack.camo, try row.flag("camo"));
    // GyrfalconPattern.GetName (10f53c0) reports the flight controller.
    if (std.mem.eql(u8, name, "Gyrfalcon")) {
        if (!row.get("target").is(name)) return error.TargetModeMismatch;
    } else try check("target", mode, try row.read(@import("../catalog/model.zig").Target, "target"));
    for ([_]Text{ "worth", "sellFor", "cashEarned" }) |field| try check(field, @as(f64, 0), try row.read(f64, field));
}

fn boundaryPet(m: *const sim.Match, key: i64) ?Leashed {
    if (Leashed.find(m, key)) |child| return child;
    // Contribute (10218a0) marks the sender immediately. Its pet is still
    // present until ProcessLeashedTower (1026760) on the next tick. Check
    // the bound child against its pre-refresh weapon in this interval.
    if (!m.dirty) return null;
    const world = if (m.world) |*w| w else return null;
    const owner = @divTrunc(key - Leashed.base, 3);
    const path: u32 = @intCast(@mod(key - Leashed.base, 3));
    const t = m.tower(owner) orelse return null;
    const h = t.handler orelse return null;
    const pet = if (h.pets[path]) |*p| p else return null;
    const pets = m.profile(t).handler.?.pets;
    for (world.data.weapons[0..world.data.firing]) |*weapon| {
        if (weapon.owner != owner or weapon.slot >= pets.len or pets[weapon.slot].path != path) continue;
        return .{ .key = key, .path = path, .name = Leashed.names[path], .pet = pet, .weapon = weapon };
    }
    return null;
}

fn boundary(a: Allocator, m: *const sim.Match, ids: *const evidence.Ids, state: Node, private: bool) !i64 {
    try check("phase", m.phase, try state.read(sim.Phase, "phase"));
    // NativeGame.State reports the one-based spawner cursor. Victory has
    // already advanced that cursor past the last completed round.
    const round = if (private and m.phase == .victory) m.number + 1 else m.number;
    try check("round", round, try state.read(u32, "round"));
    try check("lives", m.lives, try state.read(f64, "lives"));
    try check("shield", m.shield, try state.read(f64, "shield"));
    try check("cash", m.cash, try state.read(f64, "availableCash"));
    const towers = try (try state.need("towers")).list();
    var bound_children: usize = 0;
    var values = ids.valueIterator();
    while (values.next()) |key| {
        if (key.* >= sentry.key(0)) bound_children += 1;
    }
    check("tower count", m.towers.items.len + Phoenix.count(m) + bound_children, towers.len) catch |err| {
        // Sentries are world units. Listing them here distinguishes a missing
        // binding from a missing deployment without inventing owner IDs.
        if (m.world) |*world| {
            const units = world.sentries.items;
            if (units.len != 0) {
                std.log.err("{d} simulated sentries outside the tower list", .{units.len});
                for (units[0..@min(units.len, 8)]) |unit| {
                    std.log.err("sentry for tower {d} at ({d}, {d}), expires {d}", .{
                        world.data.weapons[unit.slot].owner, unit.pos.x, unit.pos.y, unit.expires,
                    });
                }
            }
        }
        return err;
    };
    try check("mapped towers", towers.len, @as(usize, ids.count()));
    var seen: std.AutoHashMapUnmanaged(i64, void) = .empty;
    for (towers) |row| {
        const id = try row.read(i64, "id");
        const key = ids.get(id) orelse return error.UnknownRecordedTower;
        if ((try seen.getOrPut(a, key)).found_existing) return error.DuplicateRecordedTower;
        if (row.get("model").is(Phoenix.name) or Phoenix.find(m, key) != null) {
            try checkPhoenix(a, m, key, row);
            continue;
        }
        const Companion = @import("../towers/heroes/hero.zig").Companion;
        if (key >= Companion.base) {
            const c = Companion.find(m, key) orelse return error.MissingCompanion;
            const sauce = std.mem.startsWith(u8, c.name, "HotSauceCreature");
            const dark = std.mem.eql(u8, c.name, "DarkPhoenixV1");
            const family = if (c.item) |u| @tagName(u.kind) else if (std.mem.eql(u8, c.name, "ComancheDefenceHeli")) "HeliPilot" else if (dark) "DarkPhoenix" else if (sauce) "HotSauceCreature" else if (std.mem.eql(u8, c.name, "SpiritTower")) "Spirit-Tower" else if (std.mem.eql(u8, c.name, "DroneSwarmDrone")) "Drone" else if (std.mem.eql(u8, c.name, "UCAVPerma")) "UCAV" else c.name;
            if (!row.get("model").is(c.name) or !row.get("tower").is(family)) return error.TowerModelMismatch;
            try check("owner", m.data().player, try row.read(i64, "owner"));
            const tier: u32 = if (sauce or c.item != null) (if (std.mem.endsWith(u8, c.name, "V3")) @as(u32, 3) else if (std.mem.endsWith(u8, c.name, "V2")) @as(u32, 2) else 1) else @intFromBool(dark);
            try check("tiers", [3]u32{ tier, 0, 0 }, try row.get("tiers").decode(a, [3]u32));
            try check("x", c.pos.x, try row.read(f32, "x"));
            try check("y", c.pos.y, try row.read(f32, "y"));
            try check("damageDealt", c.damage, try row.read(u64, "damageDealt"));
            try check("pops", c.pops, try row.read(u64, "pops"));
            try check("range", c.range, try row.read(f32, "range"));
            try check("camo", c.camo, try row.flag("camo"));
            if (c.item != null and c.item.?.kind == .CreepyIdol) {
                if (!row.get("target").is("None")) return error.TargetModeMismatch;
            } else if (c.mode) |mode| {
                try check("target", mode, try row.read(@import("../catalog/model.zig").Target, "target"));
            } else if (!row.get("target").is("None") or row.get("targets").exists()) return error.TargetModeMismatch;
            const worth = if (c.item != null and c.item.?.kind == .ShootyTurret) c.item.?.worth else 0;
            try check("worth", worth, try row.read(f32, "worth"));
            for ([_]Text{ "sellFor", "cashEarned" }) |field| try check(field, @as(f64, 0), try row.read(f64, field));
            continue;
        }
        if (key >= wards.Ward.base) {
            const w = if (m.world) |*w| w else return error.MissingWorld;
            const unit = wards.find(w, key) orelse return error.MissingWard;
            if (!row.get("model").is(wards.Ward.name) or !row.get("tower").is(wards.Ward.name)) return error.TowerModelMismatch;
            if (row.get("targets").exists() or !row.get("target").is("None")) return error.TargetModeMismatch;
            try check("owner", m.data().player, try row.read(i64, "owner"));
            try check("tiers", [3]u32{ 0, 0, 0 }, try row.get("tiers").decode(a, [3]u32));
            try check("x", unit.pos.x, try row.read(f32, "x"));
            try check("y", unit.pos.y, try row.read(f32, "y"));
            try check("range", unit.spec.radius, try row.read(f32, "range"));
            try check("camo", false, try row.flag("camo"));
            try check("canSell", false, try row.flag("canSell"));
            for ([_]Text{ "damageDealt", "pops", "worth", "sellFor", "cashEarned" }) |field| try check(field, @as(f64, 0), try row.read(f64, field));
            continue;
        }
        if (key >= carrier.Plane.base) {
            const w = if (m.world) |*w| w else return error.MissingWorld;
            const i = carrier.find(w, key) orelse return error.MissingPlane;
            const plane = w.cycles[i].plane.?;
            const weapon = w.data.weapons[i];
            try checkChild(a, m, row, plane.name, plane, weapon.attack, weapon.mode);
            continue;
        }
        if (key >= Leashed.base) {
            const child = boundaryPet(m, key) orelse return error.MissingPet;
            const owner = m.tower(child.weapon.owner) orelse return error.MissingPet;
            const attack = if (child.weapon.generation == owner.generation) child.weapon.attack else m.profile(owner).weapons[child.weapon.slot].attack;
            try checkChild(a, m, row, child.name, child.pet, attack, child.weapon.mode);
            continue;
        }
        if (key >= sentry.key(0)) {
            const w = if (m.world) |*w| w else return error.MissingWorld;
            for (w.sentries.items) |*unit| {
                if (sentry.key(unit.id) != key) continue;
                const design = w.attack(unit.spawner).value(.sentries)[unit.choice];
                try checkChild(a, m, row, design.name, unit, design.attack, unit.mode);
                break;
            } else return error.MissingTower;
            continue;
        }
        const t = m.tower(key) orelse return error.MissingTower;
        const d = m.data();
        errdefer std.log.err("recorded tower {d}, simulated tower {d}", .{ id, key });
        if (!row.get("tower").is(d.shop[t.shop].name) or !row.get("model").is(m.modelName(t))) return error.TowerModelMismatch;
        try check("owner", d.player, try row.read(i64, "owner"));
        try check("tiers", t.tiers, try row.get("tiers").decode(a, [3]u32));
        if (private and (t.paragon != null or row.has("paragonDegree"))) {
            const paragon = t.paragon orelse return error.UnexpectedParagon;
            const delay = m.profile(t).paragon_delay orelse return error.UnexpectedParagon;
            const pending = paragon.ready -| delay == m.tick;
            try check("paragonPending", pending, try row.read(bool, "paragonPending"));
            const degree: i32 = if (pending) -1 else @intCast(paragon.value.degree);
            try check("paragonDegree", degree, try row.read(i32, "paragonDegree"));
            try check("cashInvestment", paragon.value.paid, try row.read(u32, "cashInvestment"));
        }
        // The private bridge exports TargetType.id even for an unarmed
        // tower. "None" is the native sentinel when targetTypes is null.
        if (private and (try masks.ambushSelector(row, t) or (t.modesFor(m.profile(t)).len == 0 and !row.get("targets").exists() and row.get("target").is("None")))) {
            if (t.mode != null) return error.TargetModeMismatch;
        } else try check("target", t.mode, try row.read(?@import("../catalog/model.zig").Target, "target"));
        try check("damageDealt", t.damage, try row.read(u64, "damageDealt"));
        try check("pops", t.pops, try row.read(u64, "pops"));
        try check("worth", t.worth, try row.read(f32, "worth"));
        try check("sellFor", t.sale(d.sell), try row.read(f32, "sellFor"));
        try check("range", m.effectiveRange(t), try row.read(f32, "range"));
        try check("camo", m.canTargetCamo(t), try row.read(bool, "camo"));
        try check("canSell", @import("../boss/towers.zig").canSell(m, t), try row.read(bool, "canSell"));
        // The private bridge serializes Tower.cashEarned and Bank.cash as
        // single-precision values (Bank.Collect, 10206a0). Read their shortest
        // decimal representation at the original precision, just like worth.
        if (private) {
            if (row.has("cashEarned")) try check("cashEarned", @as(f32, @floatCast(t.earned)), try row.read(f32, "cashEarned"));
            if (m.profile(t).farm) |farm| {
                if (d.setup.economy.farms[farm].bank != null and row.has("bank")) try check("bank", t.bank, try row.read(f32, "bank"));
            }
        } else if (row.has("cashEarned")) try check("cashEarned", t.earned, try row.read(f64, "cashEarned"));
        inline for (.{ "x", "y" }) |k| {
            const observed = try row.read(f64, k);
            if (@abs(@as(f64, @field(t.pos, k)) - observed) >= 0.01) return error.PositionMismatch;
        }
    }
    return @as(i64, m.tick) - try state.read(u32, "tick");
}

fn recordPurchase(a: Allocator, m: *const sim.Match, ids: *evidence.Ids, pending: *const Pending, after: Node) !void {
    var added: ?i64 = null;
    for (try after.items("towers")) |t| {
        const id = try t.read(i64, "id");
        if (ids.contains(id) or (pending.tick == m.tick and pending.retired.contains(id))) continue;
        if (added != null or id < 0 or id > 0xffffffff) return error.UnexpectedPurchase;
        added = id;
    }
    try ids.put(a, added orelse return error.MissingPurchase, m.next_id - 1);
}

fn bindAbility(m: *const sim.Match, ids: *const evidence.Ids, state: Node, recorded_id: i64) !i64 {
    const list = try state.items("abilities");
    var rec_tower: ?i64 = null;
    var ability_name: ?Text = null;
    for (list) |row| {
        if (try row.read(i64, "id") == recorded_id) {
            rec_tower = try row.read(i64, "tower");
            ability_name = try row.str("name");
            break;
        }
    }
    const tower = rec_tower orelse return error.UnknownRecordedAbility;
    const name = ability_name orelse return error.UnknownRecordedAbility;
    var rank: usize = 0;
    for (list) |row| {
        const id = try row.read(i64, "id");
        if (id == recorded_id) break;
        if (try row.read(i64, "tower") == tower and row.get("name").is(name)) rank += 1;
    }
    const sim_tower = ids.get(tower) orelse return error.UnknownRecordedTower;
    var seen: usize = 0;
    for (m.abilities.slots.items) |slot| {
        if (slot.owner != sim_tower or !std.mem.eql(u8, slot.spec.name, name)) continue;
        if (seen == rank) return slot.id;
        seen += 1;
    }
    return error.MissingAbility;
}

// Headless traces carry ObjectId.Raw, while PCAT uses scene keys. The first
// removable has raw ID 27 in the 27219645 headless captures. Map.Initialise
// (129b1c0) attaches ordinary removeables before regen controls in model order
// (1273270). AddBehaviorFromModelAndBox (12730a0) allocates a proxy and a box.
fn recordedMapId(spec: *const @import("../catalog/types/maps.zig").Spec, op: sim.Op, raw: i64) !i64 {
    var next: i64 = 27;
    for (spec.obstacles) |o| {
        if (o.regen != null and op == .remove) continue;
        if (op == .remove and raw == next) return o.id;
        next += 2;
    }
    if (op == .gizmo) {
        // PathManager, Spawner, then the first gizmo's owning entity.
        // CreateMap (12933d0, 12a2b80) omits disabled areas. Each supported
        // MapGizmo (12a5df0) has one behaviour in addition to its entity.
        next += 3;
        for (spec.regions) |area| next += @intFromBool(area.enabled);
        for (spec.controls) |control| {
            if (control.kind != .gizmo) continue;
            if (raw == next) return control.id;
            next += 3;
        }
    }
    return error.UnknownMapObject;
}

test "recorded gizmo IDs count enabled areas and skip scene-only controls" {
    const maps = @import("../maps/maps.zig");
    const area = maps.Region{ .enabled = true, .area = maps.inactive, .wall = null, .circles = &.{} };
    var hidden = area;
    hidden.enabled = false;
    const spec = maps.Spec{
        .regions = &.{ area, hidden },
        .controls = &.{
            .{ .kind = .click, .id = 90, .name = "Click", .x = 0, .y = 0, .price = 0, .canUse = true, .offlineOnly = true },
            .{ .kind = .gizmo, .id = 91, .name = "Motor", .x = 0, .y = 0, .price = 0, .canUse = true, .offlineOnly = false },
            .{ .kind = .gizmo, .id = 92, .name = "Core", .x = 0, .y = 0, .price = 0, .canUse = true, .offlineOnly = false },
        },
    };
    try std.testing.expectEqual(91, try recordedMapId(&spec, .gizmo, 31));
    try std.testing.expectError(error.UnknownMapObject, recordedMapId(&spec, .gizmo, 32));
    try std.testing.expectEqual(92, try recordedMapId(&spec, .gizmo, 34));
}

fn resolveAction(m: *const sim.Match, ids: *const evidence.Ids, state: Node, command: Decision, private: bool) !sim.Action {
    var action = try command.action(m.data());
    if (command.op == .ability) {
        action.id = try bindAbility(m, ids, state, command.id orelse return error.UnknownRecordedAbility);
    } else if (command.op == .remove or command.op == .gizmo) {
        if (private) action.id = try recordedMapId(&m.data().maps, command.op, action.id);
    } else if (command.id) |id| {
        action.id = ids.get(id) orelse return error.UnknownRecordedTower;
    }
    if (command.target) |target| {
        action.target = ids.get(target) orelse return error.UnknownRecordedTower;
    }
    return action;
}

fn bindCompanions(a: Allocator, m: *const sim.Match, ids: *evidence.Ids, after: Node) !void {
    for (try after.items("towers")) |row| {
        const raw = try row.read(i64, "id");
        if (ids.contains(raw)) continue;
        const Companion = @import("../towers/heroes/hero.zig").Companion;
        for (0..Companion.slots(m)) |i| {
            const c = Companion.at(m, i) orelse continue;
            if (!row.get("model").is(c.name)) continue;
            var bound = ids.valueIterator();
            while (bound.next()) |key| {
                if (key.* == c.key) break;
            } else {
                try ids.put(a, raw, c.key);
                break;
            }
        } else return error.MissingCompanion;
    }
}

fn trackIds(a: Allocator, m: *const sim.Match, ids: *evidence.Ids, pending: *const Pending, command: Decision, after: Node) !void {
    switch (command.op) {
        .place => try recordPurchase(a, m, ids, pending, after),
        .power => if (command.power.?.tower()) try recordPurchase(a, m, ids, pending, after),
        .item => try bindCompanions(a, m, ids, after),
        .sell, .upgrade, .paragon, .ability => {
            // BloodSacrifice.Activate (114aea0) removes the target immediately.
            if (command.op == .ability and command.target == null) return;
            if (ids.count() <= m.towers.items.len and command.op == .upgrade) return;
            // Retire sacrificed IDs from the action map immediately. Only
            // the pre-process observation can still see Paragon sacrifices.
            var it = ids.iterator();
            while (it.next()) |item| {
                const key = item.value_ptr.*;
                if (command.op == .upgrade and key >= sentry.key(0) and key < Leashed.base) {
                    if (m.world) |*w| {
                        for (w.sentries.items) |unit| {
                            if (sentry.key(unit.id) == key) break;
                        } else _ = ids.remove(item.key_ptr.*);
                    }
                    continue;
                }
                if (key >= Phoenix.summon_base) continue;
                const owner = if (key >= Phoenix.id(0)) key - Phoenix.id(0) else key;
                if (m.tower(owner) == null) _ = ids.remove(item.key_ptr.*);
            }
        },
        else => {},
    }
}

test "upgrades and targeted abilities retire sacrificed towers and their permanent children" {
    const a = std.testing.allocator;
    var m: sim.Match = undefined;
    m.towers = .empty;
    defer m.towers.deinit(a);
    const temple = try m.towers.addOne(a);
    temple.id = 1;
    var ids: evidence.Ids = .empty;
    defer ids.deinit(a);
    for ([_]sim.Op{ .upgrade, .paragon, .ability }) |op| {
        try ids.put(a, 10, 1);
        try ids.put(a, 11, 2);
        try ids.put(a, 12, Phoenix.id(2));
        try ids.put(a, 13, 3);
        try ids.put(a, 14, Phoenix.summon_base);
        try trackIds(a, &m, &ids, &.{}, .{ .op = op, .id = 10, .target = if (op == .ability) 11 else null }, .{});
        try std.testing.expectEqual(2, ids.count());
        try std.testing.expect(ids.contains(10) and ids.contains(14));
    }
}

// ParagonTower.OnUpgraded (94a850) sets doSacrifice. Process (10833a0)
// destroys the other towers on the next tick. Keep the simulated victims
// for observation only. Neither commands nor frame evidence can use them.
const Pending = struct {
    tick: u32 = 0,
    victims: std.ArrayList(sim.Tower) = .empty,
    planes: std.ArrayList(i64) = .empty,
    retired: evidence.Ids = .empty,

    fn capture(self: *Pending, a: Allocator, m: *const sim.Match, ids: *const evidence.Ids, action: sim.Action) !void {
        if (action.op != @backingInt(sim.Op.paragon)) return;
        if (self.tick != m.tick) {
            self.victims.clearRetainingCapacity();
            self.planes.clearRetainingCapacity();
            self.retired.clearRetainingCapacity();
            self.tick = m.tick;
        }
        const buyer = m.tower(action.id) orelse return error.UnknownRecordedTower;
        // DestroyChildTowersOnUpgrade.TowerUpgraded (1047ec0) removes
        // the buyer's fighters before the deferred sacrifice runs.
        var children = ids.iterator();
        while (children.next()) |item| {
            const key = item.value_ptr.*;
            if (key < carrier.Plane.base or key >= wards.Ward.base) continue;
            const world = if (m.world) |*w| w else continue;
            const i = carrier.find(world, key) orelse continue;
            const plane = world.cycles[i].plane.?;
            if (plane.reset and plane.parent == buyer.id) try self.planes.append(a, item.key_ptr.*);
        }
        for (m.towers.items) |t| {
            if (t.id == buyer.id or t.shop != buyer.shop) continue;
            try self.victims.append(a, t);
            var it = ids.iterator();
            while (it.next()) |item| {
                const key = item.value_ptr.*;
                if (key == t.id or key == Phoenix.id(t.id)) try self.retired.put(a, item.key_ptr.*, key);
            }
        }
    }

    const Observation = struct { m: *sim.Match, ids: *const evidence.Ids };

    fn observe(self: *const Pending, a: Allocator, m: *sim.Match, ids: *const evidence.Ids) !Observation {
        if (self.tick != m.tick or self.victims.items.len == 0) return .{ .m = m, .ids = ids };
        // A read-only view with independent roster, ID map and policy scratch.
        // Do not rebuild the world, advance its clocks or consume RNG.
        const view = try a.create(sim.Match);
        view.* = m.*;
        view.output = .init(a);
        view.towers = try m.towers.clone(a);
        try view.towers.appendSlice(a, self.victims.items);
        const keys = try a.create(evidence.Ids);
        keys.* = try ids.clone(a);
        for (self.planes.items) |id| _ = keys.remove(id);
        var it = self.retired.iterator();
        while (it.next()) |item| {
            const slot = try keys.getOrPut(a, item.key_ptr.*);
            if (slot.found_existing) return error.DuplicateRecordedTower;
            slot.value_ptr.* = item.value_ptr.*;
        }
        return .{ .m = view, .ids = keys };
    }
};

test "Paragon sacrifices are observable for the purchase tick only and cannot be commanded" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: sim.Match = undefined;
    m.towers = .empty;
    m.tick = 14;
    var ids: evidence.Ids = .empty;
    for (1..5) |i| {
        const t = try m.towers.addOne(a);
        t.id = @intCast(i);
        t.shop = @intFromBool(i == 2);
        try ids.put(a, t.id + 100, t.id);
    }
    var pending = Pending{};
    try pending.capture(a, &m, &ids, .{ .op = @backingInt(sim.Op.paragon), .id = 1 });
    m.towers.items.len = 2;
    try trackIds(a, &m, &ids, &pending, .{ .op = .paragon, .id = 101 }, .{});
    const now = try pending.observe(a, &m, &ids);
    try std.testing.expectEqual(4, now.m.towers.items.len);
    try std.testing.expectEqual(4, now.ids.count());
    try std.testing.expect(!ids.contains(103) and !ids.contains(104));
    m.tick += 1;
    const later = try pending.observe(a, &m, &ids);
    try std.testing.expectEqual(2, later.m.towers.items.len);
    try std.testing.expectEqual(2, later.ids.count());
}

test "a placement beside pending sacrifices binds only the purchased tower" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: sim.Match = undefined;
    m.tick = 12;
    m.next_id = 5;
    var ids: evidence.Ids = .empty;
    try ids.put(a, 101, 1);
    var pending = Pending{ .tick = m.tick };
    try pending.retired.put(a, 102, 2);
    try pending.retired.put(a, 103, 3);
    const after = try ingest.parse(a,
        \\{"towers":[{"id":101},{"id":102},{"id":104},{"id":103}]}
    );
    try recordPurchase(a, &m, &ids, &pending, after);
    try std.testing.expectEqual(4, ids.get(104).?);
    try std.testing.expectEqual(2, ids.count());
    m.tick += 1;
    try std.testing.expectError(error.UnexpectedPurchase, recordPurchase(a, &m, &ids, &pending, after));
}

const DuringRunner = struct {
    a: Allocator,
    m: *sim.Match,
    ids: *evidence.Ids,
    pending: *Pending,
    retired: *evidence.Ids,
    state: *Node,
    events: []const Node,
    index: usize = 0,
    private: bool,
    base_delta: i64,

    fn hook(self: *DuringRunner) evidence.Hook {
        return .{ .ctx = self, .at = applyAt };
    }

    fn applyAt(ctx: *anyopaque, tick: u32) !void {
        const self: *DuringRunner = @ptrCast(@alignCast(ctx));
        while (self.index < self.events.len) {
            const event = self.events[self.index];
            const when = try event.read(u32, "tick");
            if (when > tick) return;
            if (when < tick) return error.DuringTickMismatch;
            if (self.m.frame != try event.read(u32, "frame")) return error.DuringFrameMismatch;
            const command = try Decision.parse(try event.need("action"));
            const action = try resolveAction(self.m, self.ids, self.state.*, command, self.private);
            if (self.private) try self.pending.capture(self.a, self.m, self.ids, action);
            try self.m.apply(action);
            const after = try event.need("after");
            // UCAV.Activate (11a1af0) immediately replaces the permanent
            // flyer. Retire its opaque ID before the new weapon can fire.
            if (command.op == .ability) for (self.m.abilities.children.items) |child| {
                if (child.pending or child.birth != self.m.clock) continue;
                const t = self.m.tower(child.owner) orelse continue;
                if (self.m.profile(t).drones == null) continue;
                try self.m.ensureBound();
                const Companion = @import("../towers/heroes/hero.zig").Companion;
                var entries = self.ids.iterator();
                while (entries.next()) |entry| {
                    const key = entry.value_ptr.*;
                    if (key < Companion.base or Companion.find(self.m, key) != null) continue;
                    const raw = entry.key_ptr.*;
                    try self.retired.put(std.heap.smp_allocator, raw, key);
                    _ = self.ids.remove(raw);
                }
                try bindCompanions(self.a, self.m, self.ids, after);
                break;
            };
            try trackIds(self.a, self.m, self.ids, self.pending, command, after);
            try bindPhoenix(self.a, self.m, self.ids, after);
            self.state.* = after;
            const obs = try self.pending.observe(self.a, self.m, self.ids);
            const delta = try boundary(self.a, obs.m, obs.ids, after, self.private);
            if (self.private) try check("elapsed ticks", delta, self.base_delta);
            self.index += 1;
        }
    }
};

pub const Progress = struct {
    audit: ?evidence.Audit = null,
    decision: ?usize = null,
    round: ?u32 = null,
    tick: ?u32 = null,
    evidenceLine: ?usize = null,
    eventTick: ?u32 = null,
};

pub fn compare(a: Allocator, io: Io, c: *@import("../catalog/catalog.zig").Catalog, meta: Text, path: Text, frames: ?Text, writer: ?*Io.Writer, progress: *Progress, events: ?*@import("../sim/events.zig").Buffer, options: reference.Options) !Report {
    const cwd = Io.Dir.cwd();
    const trace = try ingest.parse(a, try cwd.readFileAlloc(io, path, a, .limited(128 * 1024 * 1024)));
    const source = try binding(a, meta, trace);
    if ((options.level != .standard or options.continuity) and frames == null) return error.MissingFrames;
    if (options.level == .internal and options.reference == null) return error.MissingReference;
    const profile = if (options.reference) |p| try reference.Reference.load(a, io, p, trace, frames != null) else null;
    if (writer != null and (frames == null or !std.mem.eql(u8, source, "bloons-agent"))) return error.MissingIndependentEvidence;
    const private = std.mem.eql(u8, source, "popcount-headless-v1");
    const m = try sim.Match.create(c, if (private) try trace.get("meta").read(i32, "seed") else null);
    defer m.destroy();
    m.events = events;
    const file = if (frames) |name| try cwd.openFile(io, name, .{}) else null;
    defer if (file) |f| f.close(io);
    var reader: Io.File.Reader = if (file) |f| f.readerStreaming(io, try a.alloc(u8, 2 * 1024 * 1024)) else undefined;
    var stream = evidence.Stream{ .reader = &reader.interface, .level = options.level, .continuity = options.level == .internal or options.continuity, .expected_hash = if (profile) |v| v.frame_hash else null };
    defer stream.deinit();
    if (file) |f| {
        if (options.cache_dir) |dir| {
            stream.evidence_cache = @import("evidence_cache.zig").Cache.open(a, io, f, dir, stream.expected_hash) catch |err| blk: {
                std.log.warn("evidence cache unavailable: {s}", .{@errorName(err)});
                break :blk null;
            };
        }
    }
    if (progress.audit) |*audit| {
        if (frames == null) return error.MissingFrames;
        stream.audit = audit;
    }
    errdefer {
        progress.tick = m.tick;
        if (stream.line != 0) {
            progress.evidenceLine = stream.line;
            progress.eventTick = stream.last_tick;
        }
    }
    var ids: evidence.Ids = .empty;
    var pending = Pending{};
    for (m.towers.items) |t| try ids.put(a, t.id, t.id);
    const steps = try (try trace.need("steps")).list();
    const selections = if (writer != null) try a.alloc(Selection, steps.len) else null;
    const timing = try a.alloc(i64, steps.len + 1);
    var reports: std.ArrayList(evidence.Report) = .empty;
    var state = try trace.need("initial");
    timing[0] = try boundary(a, m, &ids, state, private);
    if (profile) |v| try v.check(0, m.tick, m.rng.pending);
    if (events) |buf| buf.boundary(0, m.tick, &m.rng);
    for (steps, 1..) |step, i| {
        progress.decision = i;
        progress.round = m.number;
        const command = try Decision.parse(try step.need("action"));
        errdefer std.log.err("decision {d} ({s}), round {d}", .{ i, @tagName(command.op), m.number });
        const action = try resolveAction(m, &ids, state, command, private);
        if (private) {
            const obs = try pending.observe(a, m, &ids);
            try masks.check(a, obs.m, obs.ids, state, try View.read(obs.m), action);
            try pending.capture(a, m, &ids, action);
            if (command.op == .paragon) {
                var it = pending.retired.iterator();
                while (it.next()) |entry| try stream.retired.put(std.heap.smp_allocator, entry.key_ptr.*, entry.value_ptr.*);
            }
        }
        const before = m.tick;
        if (selections) |list| list[i - 1] = .{ .index = try Labels.lookup(try View.read(m), action) };
        if (command.op == .start) try bindPhoenix(a, m, &ids, try step.need("after"));
        const during: []const Node = if (step.has("during")) try step.items("during") else &.{};
        if (during.len != 0 and command.op != .start) return error.UnexpectedDuringActions;
        if (file != null and command.op == .start) {
            var runner = DuringRunner{ .retired = &stream.retired, .a = a, .m = m, .ids = &ids, .pending = &pending, .state = &state, .events = during, .private = private, .base_delta = timing[0] };
            const report = try stream.check(a, m, &ids, if (during.len != 0) runner.hook() else null);
            if (runner.index != during.len) return error.MissedDuringAction;
            try reports.append(a, report);
            if (selections) |list| list[i - 1].idle = m.tick - before - report.ticks;
        } else {
            if (private and command.op == .item) {
                // Older private captures sent PurchaseGeraldoItem only.
                // CreateTowerAt is a separate bridge action, represented by
                // a new tower ID on the same item boundary.
                const before_items = try state.items("towers");
                const after_items = try (try step.need("after")).items("towers");
                try m.geraldo.purchase(m, action.path, action.pos, after_items.len > before_items.len);
                try m.ensureBound();
            } else if (!private or !masks.lockedFifth(m, action)) try m.apply(action);
            if (during.len != 0) {
                var runner = DuringRunner{ .retired = &stream.retired, .a = a, .m = m, .ids = &ids, .pending = &pending, .state = &state, .events = during, .private = private, .base_delta = timing[0] };
                for (during) |event| {
                    const when = try event.read(u32, "tick");
                    if (when < m.tick) return error.DuringTickMismatch;
                    if (when > m.tick) try m.advance(when - m.tick, true);
                    try DuringRunner.applyAt(&runner, m.tick);
                }
                if (runner.index != during.len) return error.MissedDuringAction;
            }
            if (m.active) try m.advance(@import("../catalog/model.zig").max_frames, true);
            if (m.active) return error.RoundLimit;
        }
        const after = try step.need("after");
        try trackIds(a, m, &ids, &pending, command, after);
        if (events) |buf| buf.boundary(i, m.tick, &m.rng);
        state = after;
        const obs = try pending.observe(a, m, &ids);
        timing[i] = try boundary(a, obs.m, obs.ids, state, private);
        if (private) try check("elapsed ticks", timing[i], timing[0]);
        if (profile) |v| try v.check(i, m.tick, m.rng.pending);
    }
    if (file != null) {
        if (reports.items.len == 0) return error.MissingRecordedRound;
        try stream.finish(m);
        try stream.verifyHash();
    }
    if (private) {
        const obs = try pending.observe(a, m, &ids);
        try masks.check(a, obs.m, obs.ids, state, try View.read(obs.m), null);
    }
    if (stream.audit) |audit| if (audit.mismatchedFrames != 0) return error.CollectedEntityMismatch;
    const phase = m.phase;
    if (writer) |w| {
        const rows = Labels{ .catalog = m.data(), .seed = m.data().setup.seed, .outcome = phase, .recording = try digest(a, trace) };
        try m.reset(null);
        for (selections.?, 0..) |selection, i| {
            const v = try View.read(m);
            try rows.write(w, v, selection.index, i);
            const action = v.actions[selection.index];
            if (selection.idle != 0) try m.advance(selection.idle, false);
            try m.apply(action);
            if (m.active) try m.advance(@import("../catalog/model.zig").max_frames, true);
        }
    }
    return .{
        .decisions = steps.len,
        .tickDeltas = timing,
        .rngBoundaries = if (profile) |v| v.samples.len else 0,
        .level = options.level,
        .continuity = stream.continuity,
        .phase = phase,
        .rounds = reports.items,
        .source = source,
    };
}
