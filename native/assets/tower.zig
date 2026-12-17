//! A tower's raw attacks, upgrade edges and parent/child links.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const src = @import("source.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Node = out.Node;
const Text = out.Text;
const shopPrice = @import("rules.zig").shopPrice;

pub fn offers(c: *const Compiler, t: Record, comptime source_view: bool) !Node {
    var result = out.array(c.a);
    var it = try t.children("upgrades");
    const hero = try t.behavior("HeroModel") != null;
    edges: while (try it.next()) |edge| {
        const name = try edge.text("upgrade");
        const next = try edge.text("tower");
        // This build repeats the 012 -> 013 Boomerang edge.
        if (!source_view) for (try result.list()) |old| if (old.get("upgrade").is(name) and old.get("tower").is(next)) continue :edges;
        const u = try c.upgrades.get(name);
        const base = try c.selection.upgradeCost(name, c.rules.upgradeCost(try u.int("cost")));
        try out.add(c.a, &result, .{
            .upgrade = name,
            .tower = next,
            .path = u.value("path"),
            .unlocked = hero or try c.roster.unlocked(name),
            // The observer reads UpgradeModel.cost before the shop
            // rounds to a multiple of five.
            .cost = if (source_view) base else shopPrice(@floatFromInt(base)),
            .baseCost = base,
        });
    }
    return result;
}

fn totem(c: *const Compiler, spawner: Record, traits: *Node, attacks: *Node) !void {
    const child = try c.tower(try spawner.require("tower"));
    var slot: usize = 0;
    for (try attacks.list()) |attack| slot += (try attack.items("weapons")).len;
    const buffs = child.get("traits");
    try out.put(c.a, traits, "totem", .{ .local = spawner.value("withinTowerRange"), .buffs = buffs.get("buffs") });
    const links = buffs.get("radiusLinks");
    if (links.exists()) {
        if (!traits.has("radiusLinks")) try out.put(c.a, traits, "radiusLinks", out.object());
        const dst = try out.field(traits, "radiusLinks");
        for (try links.keys()) |key| {
            const index = slot + try std.fmt.parseInt(usize, key, 10);
            try out.put(c.a, dst, try std.fmt.allocPrint(c.a, "{d}", .{index}), links.get(key));
        }
    }
    for (try child.items("attacks")) |row| {
        var attack = row;
        try out.put(c.a, &attack, "totem", true);
        try out.add(c.a, attacks, attack);
    }
}

pub fn describe(c: *const Compiler, t: Record) !Node {
    const a = c.a;
    const upgrades = try offers(c, t, false);
    var features = try @import("traits.zig").describe(c, t, null);
    if (try t.behavior("HeroModel")) |hero| {
        const edges = try upgrades.list();
        const xp = if (edges.len > 0) (try c.upgrades.get(try edges[0].str("upgrade"))).value("xpCost") else graph.Value{ .int = 0 };
        try out.put(a, &features.traits, "hero", try c.selection.hero.describe(a, t, hero, xp));
    }
    var attacks = out.array(a);
    const sub = try t.behavior("SubmergeModel") != null;
    const orbit = try t.behavior("OrbitModel");
    const satellite = try t.behavior("OrbitingTowerModel") != null;
    const grave = try t.behavior("MagusPerfectusGraveyardStateManagerModel");
    const hooks = try t.behavior("MultiHookManagerModel");
    var capacity: u32 = 0;
    var it = try t.list();
    while (try it.next()) |q| {
        if (!q.has("weapons")) continue;
        if (@import("pro_powers.zig").bot(t) and try @import("pro_powers.zig").selector(q)) continue;
        if (t.truth("isParagon") and t.value("baseId").is("SniperMonkey")) {
            const crates = try @import("active.zig").crateBurst(c, q);
            if (crates.exists()) {
                try out.put(a, &features.traits, "crates", crates);
                continue;
            }
        }
        if (hooks) |manager| if (try q.behavior("TargetGrapplableModel") != null) {
            const hook = try @import("active.zig").hookSpec(c, q);
            if (!hook.exists()) return error.UnsupportedHook;
            capacity += 1;
            if (capacity == 1) try out.put(a, &features.traits, "hookPool", .{
                .spec = hook,
                .gap = try manager.frames("minTimeBetweenHooks"),
                .reload = try manager.frames("reloadTime"),
            });
            continue;
        };
        if (features.traits.has("corvus") and !src.eq(q.name(), "AttackModel_Haunt_")) continue;
        if (features.traits.has("drones") and src.eq(q.name(), "AttackModel_UAVSpawner_") and
            try @import("drones.zig").aircraft(c, q, &features.traits)) continue;
        var attack = try c.attack(q, false);
        if (grave) |m| {
            for (try m.values("attackManagerStates")) |entry| {
                const mode, const names = try entry.pair();
                const group = try t.graph.slot(try names.index());
                for (group.values) |name| if (name.is(q.name())) {
                    try out.put(a, &attack, "gateMana", mode);
                    break;
                };
            }
            if (!attack.has("gateMana")) return error.UnassignedGraveyardAttack;
        } else if (src.has(t.name(), "DarkPhoenixV")) try out.put(a, &attack, "gateMana", "phoenix");
        if (satellite) try out.put(a, &attack, "orbit", true);
        if (orbit) |spec| if (src.eq(q.name(), "AttackModel_OrbitAttack_")) {
            const display = try spec.require("projectile");
            try out.put(a, &attack, "orbit", true);
            try out.put(a, &attack, "orbitDisplay", .{
                .count = spec.value("count"),
                .radius = spec.value("range"),
                .pierce = display.value("pierce"),
                .projectile = display.name(),
            });
        };
        if (sub) try out.put(a, &attack, "submerged", std.mem.indexOf(u8, q.name(), "SubmergeAttack") != null);
        try out.add(a, &attacks, attack);
    }
    if (hooks != null) {
        if (capacity == 0) return error.MissingHook;
        try out.put(a, try out.field(&features.traits, "hookPool"), "capacity", capacity);
    }
    if (try t.behavior("TranceTotemSpawnerModel")) |q| try totem(c, q, &features.traits, &attacks);
    var targets = out.array(a);
    for (try t.values("targetTypes")) |v| try out.add(a, &targets, (try v.pair())[0]);
    // Stock profiles with no user-selectable priority still need the
    // weapon's intrinsic target. These modes have no cycling action.
    if (!targets.nonempty() and attacks.nonempty()) {
        if (t.value("baseId").is("PortableLakePro")) try out.add(a, &targets, "TargetIndependant");
        if (t.value("baseId").is("BananaFarmerPro")) try out.add(a, &targets, "Track");
    }
    try c.selection.air.pattern(a, t, &features.traits, &targets);
    try c.selection.applySale(a, t, &features.traits);
    if (try @import("knowledge.zig").Selection.targets(t, c.selection.flanking)) {
        try out.put(a, &features.traits, "flanking", c.selection.flanking.?.value("multiplier"));
    }
    var row = try out.fields(a, t, &.{ "range", "radius", "tier", "isGlobalRange", "ignoreBlockers", "blockSelling" });
    try out.extend(a, &row, .{
        .traits = features.traits,
        .remainingBehaviors = features.remaining,
        .name = t.name(),
        .BaseId = t.value("baseId"),
        .cost = c.rules.towerCost(try t.number("cost")),
        .tiers = try t.values("tiers"),
        .targets = targets,
        .upgrades = upgrades,
        .attacks = attacks,
    });
    if (try t.behavior("MonkeyTempleModel")) |temple| try out.put(a, try out.field(&row, "traits"), "temple", try @import("temple.zig").describe(c, t, temple, row));
    return row;
}
