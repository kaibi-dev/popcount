//! Grant inventory explicitly. Resolve stock, price and behavior records
//! through the same PowerDetailsModel -> PowerModel links used by the game.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const inventory = @import("../catalog/types/power_inventory.zig");
const Allocator = std.mem.Allocator;
const Record = graph.Record;
const Editor = @import("patch.zig").Editor;
const Compiler = @import("compiler.zig").Compiler;
const Node = out.Node;
const Text = out.Text;
const Grant = inventory.Grant;
const Kind = inventory.Kind;

pub const Selection = struct {
    mods: std.ArrayList(Record) = .empty,

    pub fn prep(s: Selection, a: Allocator, spec: *Node) !void {
        if (!spec.exists()) return;
        // The GameModel overload of RoadSpikesPierceModModel.Mutate
        // (1457f50) also mutates PreGamePrepModModel.projectileModel.
        for (s.mods.items) |mod| if (mod.is("RoadSpikesPierceModModel")) {
            try out.put(a, spec, "pierce", out.integral(try spec.read(f32, "pierce") + try mod.number("addition")));
        };
    }

    pub fn apply(s: *Selection, a: Allocator, m: Record) !bool {
        if (!m.any(&.{
            "SuperMonkeyStormModModel", "MonkeyBoostModModel", "ThriveModModel",
            "DartTimeModModel",         "PowerModModel",       "BananaFarmerModModel",
            "RoadSpikesPierceModModel", "GlueTrapModModel",    "MoabMineModModel",
            "CamoTrapModModel",         "AmbushTechModModel",
        })) return false;
        try s.mods.append(a, m);
        return true;
    }
};

fn behavior(parent: Record, name: Text) !Record {
    return try parent.behavior(name) orelse error.MissingPowerBehavior;
}

fn link(tower: Record) !Record {
    var it = try tower.list();
    while (try it.next()) |ab| {
        if (ab.is("AbilityModel") and ab.value("modelName").is("LinkAbility")) return behavior(ab, "TechBotLinkModel");
    }
    return error.MissingPowerBehavior;
}

fn shot(p: Record, kind: Kind) !Record {
    const behavior_name = switch (kind) {
        .RoadSpikes => "RoadSpikesModel",
        .GlueTrap => "GlueTrapModel",
        .MoabMine => "MoabMineModel",
        .CamoTrap => "CamoTrapModel",
        .CashDrop => "CashDropModel",
        else => return error.InvalidPower,
    };
    return (try behavior(p, behavior_name)).require("projectileModel");
}

fn fitFarmer(e: *Editor, t: Record, scale: f32) !void {
    try e.number(t, "range", try t.number("range") * scale);
    var it = try t.list();
    while (try it.next()) |zone| if (zone.is("CollectCashZoneModel")) {
        try e.number(zone, "attractRange", try zone.number("attractRange") * scale);
    };
}

fn modify(e: *Editor, p: Record, kind: Kind, m: Record) !void {
    if (m.is("PowerModModel")) return e.add(p, "cost", -try m.number("costDecrease"));
    switch (kind) {
        .SuperMonkeyStorm => try e.add(try behavior(p, "DamageAllModel"), "amount", try m.number("damageIncrease")),
        .MonkeyBoost, .DartTime => try e.add(try behavior(p, if (kind == .DartTime) "DartTimeModel" else "MonkeyBoostModel"), "duration", try m.number("durationIncrease")),
        .Thrive => {
            const q = try behavior(p, "ThriveModel");
            try e.add(q, "cashScale", try m.number("cashMultiplierIncrease"));
            try e.number(try q.require("increaseBloonWorthSimBehaviorModel"), "cashScale", try q.number("cashScale"));
        },
        .BananaFarmer => try fitFarmer(e, try p.require("tower"), try m.number("rangeMultiplier")),
        .BananaFarmerPro => {
            // BananaFarmerModModel.Mutate (1445430) visits each descendant
            // TowerModel, including all independent Pro upgrade paths.
            var it = try p.children("towerModels");
            while (try it.next()) |t| try fitFarmer(e, t, try m.number("rangeMultiplier"));
        },
        .RoadSpikes, .CamoTrap => try e.add(try shot(p, kind), "pierce", try m.number(if (kind == .RoadSpikes) "addition" else "pierceIncrease")),
        .GlueTrap => {
            // GlueTrapModModel.Mutate (1449f00) replaces the excluded tag.
            const projectile = try shot(p, kind);
            for ([_]Record{ projectile, try behavior(projectile, "ProjectileFilterModel") }) |filter| {
                const excluded = try filter.find("filters", "FilterOutTagModel") orelse return error.InvalidPower;
                if (!excluded.value("tag").is("Moabs")) return error.InvalidPower;
                try e.set(excluded, "tag", .{ .string = "Bad" });
            }
        },
        .MoabMine => {
            const projectile = try shot(p, kind);
            try e.add(try behavior(projectile, "DamageModel"), "damage", try m.number("damageIncrease"));
            var it = try projectile.list();
            while (try it.next()) |b| if (b.is("DamageModifierForTagModel") and b.value("tag").is("Boss")) {
                try e.add(b, "damageAddative", try m.number("damageBossIncrease"));
            };
        },
        .TechBot => try e.set(try link(try p.require("tower")), "ambushTechActive", .{ .boolean = true }),
        else => return error.UnknownPowerModifier,
    }
}

fn profile(c: *const Compiler, towers: *Node, edges: *Node, t: Record) !void {
    const raw = try c.tower(t);
    const resolved = try @import("resolve.zig").profile(c.a, raw);
    try out.put(c.a, towers, t.name(), resolved);
    try out.put(c.a, edges, t.name(), raw.get("upgrades"));
}

pub const Entry = struct {
    grant: Grant,
    model: Record,

    fn describe(entry: Entry, c: *const Compiler, towers: *Node, edges: *Node, models: *Node) !Node {
        const a = c.a;
        const p = entry.model;
        const kind = entry.grant.kind;
        errdefer std.log.err("Power {s} [{d}]", .{ p.name(), p.id });
        var row = try out.node(a, .{
            .kind = kind,
            .count = entry.grant.count,
            .price = p.value("cost"),
            .between = p.value("canBeActivatedBetweenRounds"),
        });
        if (kind.tower()) {
            const t = try p.require("tower");
            try profile(c, towers, edges, t);
            if (p.is("PowerProModel")) {
                var upgrades = try p.children("towerModels");
                while (try upgrades.next()) |next| {
                    if (next.id == t.id) continue;
                    profile(c, towers, edges, next) catch |err| {
                        if (!@import("resolve.zig").unsupported(err)) {
                            std.log.err("Power Pro {s} [{d}]", .{ next.name(), next.id });
                            return err;
                        }
                        try out.append(a, models, "unresolved", .{ .name = next.name(), .reason = @errorName(err) });
                    };
                }
            }
            if (kind == .TechBot or kind == .TechBotPrime) {
                try out.put(a, &row, "ambush", (try link(t)).value("ambushTechActive"));
                var it = try t.list();
                while (try it.next()) |b| if (b.is("AbilityModel") and b.value("modelName").is("AmbushTechAbility")) {
                    try out.put(a, &row, "radius", (try behavior(b, "AmbushTechModel")).value("radius"));
                };
            }
            if (kind == .EnergisingTotem) try out.put(a, &row, "duration", (try behavior(t, "EnergisingTotemBehaviorModel")).value("rounds"));
        } else if (kind.track()) {
            var raw = try c.shot(try shot(p, kind), null, 0);
            if (kind == .CamoTrap) try out.put(a, &raw, "behaviors", try out.without(a, raw.get("behaviors"), "AnimateOnCollideModel"));
            try out.put(a, &row, "shot", try @import("projectile.zig").resolve(a, raw, 0));
        } else switch (kind) {
            .SuperMonkeyStorm => try out.put(a, &row, "amount", out.integral(try (try behavior(p, "DamageAllModel")).number("amount"))),
            .MonkeyBoost => {
                const b = try behavior(p, "MonkeyBoostModel");
                try out.extend(a, &row, .{ .rate = b.value("rateScale"), .duration = try b.frames("duration") });
            },
            .DartTime => {
                const b = try behavior(p, "DartTimeModel");
                try out.extend(a, &row, .{ .rate = b.value("towerAttackSpeed"), .speed = b.value("bloonSpeed"), .duration = try b.frames("duration") });
            },
            .Thrive => try out.put(a, &row, "amount", (try behavior(p, "ThriveModel")).value("cashScale")),
            .CashDrop => {
                const projectile = try shot(p, kind);
                const age = try behavior(projectile, "AgeModel");
                const pickup = try behavior(projectile, "PickupModel");
                const cash = try behavior(projectile, "CashModel");
                if (!cash.truth("isPowerCash") or !cash.truth("noTransformCash") or try cash.number("minimum") != try cash.number("maximum")) return error.UnknownPowerCash;
                try out.extend(a, &row, .{
                    .amount = cash.value("minimum"),
                    .salvage = cash.value("salvage"),
                    .delay = try pickup.frames("delay"),
                    .duration = try age.frames("lifespan"),
                    .radius = pickup.value("collectRadius"),
                });
            },
            else => unreachable,
        }
        return row;
    }
};

pub fn load(a: Allocator, g: *const graph.Graph, grants: []const Grant, selection: Selection, mode: Text) ![]const Entry {
    if (grants.len == 0) return &.{};
    var pending = std.EnumMap(Kind, u32).init(.{});
    for (grants) |grant| {
        if (!grant.kind.allowed(mode)) return error.PowersDisabled;
        if (grant.count == 0) return error.InvalidPowerCount;
        if (pending.contains(grant.kind)) return error.DuplicatePower;
        pending.put(grant.kind, grant.count);
    }
    const entries = try a.alloc(Entry, grants.len);
    var n: usize = 0;
    var editor = if (selection.mods.items.len == 0) null else try Editor.init(a, g);
    const source = if (editor) |e| e.view else g;
    var models = try graph.Index.init(a, source, "powers");
    var pro = try source.root().children("powersPro");
    while (try pro.next()) |entry| try models.by_name.put(a, try entry.text("powerId"), entry);
    var it = try source.root().children("powerSet");
    while (try it.next()) |details| {
        const id = try details.text("powerId");
        const kind = std.meta.stringToEnum(Kind, id) orelse continue;
        const count = pending.get(kind) orelse continue;
        pending.remove(kind);
        const power = try models.get(id);
        if (power.truth("isDisabledByGameMode") or (power.truth("availableInMode") and !power.value("availableInMode").is(mode))) return error.PowersDisabled;
        if (editor) |*e| {
            var mods = try details.children("mods");
            while (try mods.next()) |edge| for (selection.mods.items) |m| {
                if (edge.value("mod").is(m.name())) try modify(e, power, kind, m);
            };
        }
        entries[n] = .{ .grant = .{ .kind = kind, .count = count }, .model = power };
        n += 1;
    }
    if (n != entries.len) return error.UnknownPower;
    return entries;
}

pub fn compile(c: *const Compiler, setup: *@import("preset.zig").Setup, towers: *Node, edges: *Node) !void {
    if (setup.powers.len == 0) return;
    var powers = out.array(c.a);
    for (setup.powers) |entry| try out.add(c.a, &powers, try entry.describe(c, towers, edges, &setup.models));
    try out.put(c.a, &setup.models, "powers", powers);
}
