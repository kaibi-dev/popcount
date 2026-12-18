//! Numeric projection of the local GameModel. Model records stay immutable.
//! Shared indexes resolve named upgrades, transformations and child towers.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const emit = @import("emission.zig");
const Record = graph.Record;
const Node = out.Node;
const Allocator = std.mem.Allocator;

pub const Compiler = struct {
    depth: u8 = 0,
    roster: @import("roster.zig").Roster = .{},
    a: Allocator,
    g: *const graph.Graph,
    towers: *const graph.Index,
    upgrades: graph.Index,
    layers: graph.Index,
    rules: *const @import("rules.zig").Rules,
    selection: *const @import("knowledge.zig").Selection,

    pub fn init(a: Allocator, g: *const graph.Graph, setup: *const @import("preset.zig").Setup) !Compiler {
        return .{ .a = a, .roster = setup.roster, .g = setup.selection.source, .towers = &setup.towers, .upgrades = try graph.Index.init(a, g, "upgrades"), .layers = try graph.Index.init(a, g, "bloons"), .rules = &setup.rules, .selection = &setup.selection };
    }

    pub fn attack(c: *const Compiler, q: Record, marking: bool) anyerror!Node {
        return @import("launcher.zig").attack(c, q, marking);
    }
    pub fn tower(c: *const Compiler, t: Record) anyerror!Node {
        if (c.depth >= 12) return error.RecursiveTower;
        var next = c.*;
        next.depth += 1;
        return @import("tower.zig").describe(&next, t);
    }
    pub fn projectile(c: *const Compiler, p: Record, depth: u8) anyerror!Node {
        if (depth > 8) return error.RecursiveProjectile;
        return @import("payload.zig").describe(c, p, depth);
    }
    pub fn shot(c: *const Compiler, p: Record, e: ?Record, depth: u8) anyerror!Node {
        var row = try c.projectile(p, depth);
        try out.put(c.a, &row, "emission", if (e) |v| v.kind() else "SingleEmissionModel");
        try emit.arc(c.a, &row, e);
        if (e) |v| if (v.is("ArcEmissionModel") and !v.truth("useProjectileRotation") and !v.truth("useAirUnitRotation")) {
            if (try v.behavior("EmissionRotationOffProjectileDirectionModel")) |rule| {
                // The current source profiles use Direction, never the display transform.
                if (rule.truth("useTransformRotation")) return error.UnsupportedTransformRotation;
                const step = try rule.number("angleInBetween");
                const initial = if (rule.truth("alwaysCentre")) -(@as(f32, @floatFromInt(try v.int("Count") - 1)) * step * 0.5) else try rule.number("startingOffset");
                try out.put(c.a, &row, "projectileFan", .{ initial, step });
            }
        };
        return row;
    }
};

const Projection = struct {
    tower: Record,
    result: anyerror!struct { profile: anyerror!Node, upgrades: Node } = undefined,

    fn project(c: *const Compiler, t: Record) @FieldType(Projection, "result") {
        const raw = try c.tower(t);
        return .{
            .profile = @import("resolve.zig").profile(c.a, raw),
            .upgrades = raw.get("upgrades"),
        };
    }

    const Queue = struct {
        jobs: []Projection,
        next: std.atomic.Value(usize) = .init(0),

        fn work(q: *Queue, compiler: *const Compiler, arena: *std.heap.ArenaAllocator) void {
            var c = compiler.*;
            c.a = arena.allocator();
            while (true) {
                const i = q.next.fetchAdd(1, .monotonic);
                if (i >= q.jobs.len) return;
                const job = &q.jobs[i];
                job.result = project(&c, job.tower);
            }
        }
    };

    fn run(jobs: []Projection, c: *const Compiler) !void {
        var queue = Queue{ .jobs = jobs };
        var threads: [11]std.Thread = undefined;
        const count = @min(threads.len + 1, std.Thread.getCpuCount() catch 1, 1 + jobs.len / 64);
        // The outer scratch arena owns both the worker arenas and their
        // backing blocks. JSON arrays retain their allocator through linking.
        const arenas = try c.a.alloc(std.heap.ArenaAllocator, count);
        for (arenas) |*arena| arena.* = .init(c.a);
        var n: usize = 0;
        while (n + 1 < count) : (n += 1) {
            threads[n] = std.Thread.spawn(.{ .stack_size = 8 * 1024 * 1024 }, Queue.work, .{ &queue, c, &arenas[n] }) catch break;
        }
        queue.work(c, &arenas[n]);
        for (threads[0..n]) |t| t.join();
    }
};

/// Use the installed order for records. Link upgrade edges after every
/// eligible tower is known so order cannot hide a missing upgrade.
pub fn populate(a: Allocator, g: *const graph.Graph, setup: *@import("preset.zig").Setup) !void {
    const c = try Compiler.init(a, g, setup);
    if (c.selection.streams) |m| try out.put(a, &setup.models, "streams", .{
        .interval = try m.frames("rate"),
        .offset = m.value("endPointOffset"),
        .jitter = m.value("positionRandomness"),
        .shot = try @import("ability_effects.zig").shot(&c, m, "projectile"),
    });
    const sites = setup.snapshot.get("placements");
    var towers = out.object();
    var edges = out.object();
    var paragons = out.object();
    var it = try c.g.root().children("towers");
    var jobs = try std.ArrayList(Projection).initCapacity(a, it.items.len);
    while (try it.next()) |t| {
        if (t.truth("isSubTower") or !sites.has(try t.text("baseId"))) continue;
        if (try t.int("towerSet") == 64 and try t.behavior("PowerProTowerModel") != null) continue;
        jobs.appendAssumeCapacity(.{ .tower = t });
    }
    try Projection.run(jobs.items, &c);
    try towers.v.object.ensureTotalCapacity(a, jobs.items.len);
    try edges.v.object.ensureTotalCapacity(a, jobs.items.len);
    for (jobs.items) |*job| {
        const t = job.tower;
        errdefer std.log.err("Cannot compile {s} (record {d})", .{ t.name(), t.id });
        const result = try job.result;
        const profile = result.profile catch |e| {
            if (@import("resolve.zig").unsupported(e)) {
                if (t.truth("isParagon")) {
                    try out.append(a, &setup.models, "unresolved", .{ .name = t.name(), .reason = @errorName(e) });
                    continue;
                }
            }
            return e;
        };
        if (t.truth("paragonUpgrade") and try c.roster.unlocked(try (try t.require("paragonUpgrade")).text("upgrade"))) {
            const edge = try t.require("paragonUpgrade");
            const name = try edge.text("upgrade");
            const base = try c.selection.upgradeCost(name, c.rules.upgradeCost(try (try c.upgrades.get(name)).int("cost")));
            const family = try t.text("baseId");
            const target = try edge.text("tower");
            const entry = paragons.get(family);
            if (entry.exists() and (!entry.get("model").is(target) or try entry.read(i32, "base") != base)) return error.AmbiguousParagon;
            if (!entry.exists()) try out.put(a, &paragons, family, .{ .name = name, .model = target, .base = base, .cost = @import("rules.zig").shopPrice(@floatFromInt(base)) });
            try out.append(a, try out.field(&paragons, family), "sources", t.name());
        }
        try out.put(a, &towers, t.name(), profile);
        try out.put(a, &edges, t.name(), result.upgrades);
    }
    try @import("power_inventory.zig").compile(&c, setup, &towers, &edges);
    try @import("map_towers.zig").attach(&c, setup.models, &towers, &edges);
    for (try sites.keys()) |id| if (!towers.has(id)) return error.MissingShopModel;
    try link(a, &towers, edges);
    if (paragons.nonempty()) {
        const data = try g.root().require("paragonDegreeDataModel");
        var degrees = try out.fields(a, data, &.{
            "attackCooldownReductionX",  "piercePercentPerDegree",    "pierceIncreasePerDegree",
            "damagePercentPerDegree",    "damageIncreasePerDegree",   "damageIncreaseForDegrees",
            "degreeCount",               "maxPowerFromPops",          "maxPowerFromMoneySpent",
            "maxPowerFromNonTier5Count", "maxPowerFromTier5Count",    "popsOverX",
            "moneySpentOverX",           "nonTier5TowersMultByX",     "tier5TowersMultByX",
            "bonusBossDamagePercent",    "bonusBossDamagePerDegrees", "cashEarnedContributionModifier",
            "paidContributionPenalty",
        });
        try out.put(a, &degrees, "thresholds", try data.values("powerDegreeRequirements"));
        try out.put(a, &setup.models, "degrees", degrees);
        // Retain a separate link. The game's paragonUpgrade has path -1.
        for (try paragons.keys()) |name| if (towers.has(try paragons.get(name).str("model"))) try out.put(a, try out.field(&towers, name), "paragonUpgrade", paragons.get(name));
    }
    if (sites.has("Geraldo")) try out.put(a, &setup.models, "geraldo", try @import("items.zig").project(&c));
    try out.put(a, &setup.models, "towers", towers);
}

pub fn link(a: Allocator, towers: *Node, edges: Node) !void {
    // MorphTower.TowerUpgraded (1177040) restores the matching form
    // after promotion. Keep reversible links out of the acyclic upgrade graph.
    for (try towers.keys()) |name| {
        const form = towers.get(name).get("traits").get("form");
        if (!form.exists()) continue;
        const alt = try out.field(try out.field(towers, try form.string()), "traits");
        if (alt.has("form")) continue;
        try out.extend(a, alt, .{ .form = name, .masked = true });
    }
    for (try towers.keys()) |name| {
        const masked = try towers.get(name).get("traits").flag("masked");
        const upgrades = try out.field(try out.field(towers, name), "upgrades");
        for (try edges.items(name)) |q| {
            const normal = try q.str("tower");
            const next = if (masked) try towers.get(normal).get("traits").str("form") else normal;
            if (!try q.flag("unlocked") or !towers.has(next)) continue;
            var edge = try out.node(a, .{ .path = q.get("path"), .cost = q.get("cost"), .model = next });
            if (q.has("baseCost")) try out.put(a, &edge, "baseCost", q.get("baseCost"));
            try out.add(a, upgrades, edge);
        }
    }
}
