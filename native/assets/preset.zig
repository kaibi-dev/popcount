//! Create one idle solo snapshot plus the corresponding catalog inputs.
//! Values borrow the game model and scene until packing completes.
const std = @import("std");
const src = @import("source.zig");
const graph = @import("graph.zig");
const data = @import("data.zig");
const rules = @import("rules.zig");
const shop = @import("shop.zig");
const scene = @import("scene.zig");
const knowledge = @import("knowledge.zig");
const out = @import("output.zig");
const inventory = @import("power_inventory.zig");
const digest = @import("../ingest/digest.zig").digest;
const Vec = @import("../core/track.zig").Vec;
const Text = src.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

pub const Options = struct {
    map: Text,
    difficulty: Text = "Medium",
    mode: Text = "Standard",
    seed: i32 = 0,
    start_round: ?u32 = null,
    probe: ?@import("../core/probe.zig").Probe = null,
    end_round: ?u32 = null,
    hero: ?Text = null,
    knowledge: []const Text = &.{},
    powers: []const @import("../catalog/types/power_inventory.zig").Grant = &.{},
    points: ?[]const Vec = null,
    grid: @import("../catalog/types/grid.zig").Layout = .wide,
    wave_overrides: ?Node = null,
    boss: ?@import("../boss/spec.zig").Family = null,
    elite: bool = false,
    roster: Node = .{},
};

pub const Setup = struct {
    authored_split: Node = .{},
    snapshot: Node,
    models: Node,
    towers: graph.Index,
    roster: @import("roster.zig").Roster = .{},
    rules: rules.Rules,
    selection: knowledge.Selection,
    powers: []const inventory.Entry = &.{},

    pub fn load(a: Allocator, g: *const graph.Graph, game: *const data.Game, raw: *const data.Scene, options: Options) !Setup {
        const name = options.map;
        const map = try game.map(name);
        var r = try rules.Rules.resolve(a, game, options.difficulty, if (src.eq(options.mode, "CHIMPS")) "Clicks" else options.mode);
        r.first = options.start_round orelse r.first;
        const calendar = @import("../catalog/types/calendar.zig");
        r.last = options.end_round orelse if (options.boss != null) calendar.last else r.last;
        if (options.probe) |probe| {
            if (options.start_round != null or options.end_round != null) return error.ConflictingRounds;
            r.first = probe.first;
            r.last = probe.last;
            r.lives = @floatFromInt(probe.lives);
            r.max_lives = @max(r.lives, r.max_lives);
        }
        if (r.first == 0 or r.first > r.last or r.last > 9999) return error.InvalidRound;
        const event = try @import("../boss/compile_calendar.zig").plan(a, options.boss, options.elite, r.first, r.last);
        if (event.models.len != 0 and src.eq(r.mode, "Apopalypse")) return error.OverlappingBossMode;
        var k = try knowledge.Selection.load(a, g, &r, options.knowledge, options.hero);
        // Probe cash is the observed opening balance, after More Cash.
        if (options.probe) |probe| r.cash = @floatFromInt(probe.cash);
        if (src.eq(r.mode, "Clicks")) k.source = try @import("chimps.zig").apply(a, g);
        const layout = try scene.Map.load(a, raw, name, r.reverse);
        const routing = try layout.routing();
        const geometry = try layout.geometry(k.restrictions);
        const geometry_hash = try digest(a, geometry);
        var waves = try rules.Waves.load(a, g, game, &r, options.probe != null);
        if (options.wave_overrides) |overrides| try @import("wave_overrides.zig").apply(a, &waves, overrides);
        const layers = try @import("bloons.zig").loadWithBosses(a, g, &r, waves.rounds, waves.freeplay, game.variants, event.models);
        const towers = try graph.Index.init(a, k.source, "towers");
        var store = try shop.Store.load(a, g, &towers, &r, &k, options.hero);
        const roster = try @import("roster.zig").Roster.load(a, options.roster);
        try roster.restrict(a, &store.shop);
        const powers = try inventory.load(a, k.source, options.powers, k.powers, r.mode);
        for (powers) |entry| if (entry.grant.kind.tower()) try store.addPower(try entry.model.require("tower"), &r, &k);
        const map_power = layout.script.get("power");
        if (map_power.exists()) try store.addPower(try @import("map_towers.zig").tower(k.source, map_power), &r, &k);
        try store.grid(geometry, layout.terrain, options.points orelse try options.grid.points(a));

        const meta = try out.node(a, .{ .backend = "popcount-catalog", .patch = src.build, .patchSource = "local", .revision = src.build, .source = "base", .map = name, .difficulty = r.difficulty, .mode = r.mode, .hero = options.hero, .customMapCode = null, .seed = options.seed, .knowledge = k.names, .unlocks = roster.hash, .sources = .{ .model = src.model_hash, .gameData = src.game_data_hash, .scripts = src.scripts_hash, .scene = raw.sha256[0..] } });
        const state = try out.node(a, .{ .round = r.first, .tick = 0, .frame = 0, .lives = r.lives, .shield = out.integral(k.shield), .availableCash = r.cash, .towers = out.array(a), .abilities = out.array(a), .player = -1, .startRound = r.first, .endRound = r.last, .fast = false });
        var snapshot = try out.node(a, .{ .schema = 1, .meta = meta, .geometry = geometry, .geometryHash = geometry_hash, .state = state, .placements = store.sites, .shop = store.shop, .rounds = waves.rounds, .towerDetails = out.array(a) });
        // Legacy snapshots intentionally keep their existing digest.
        if (options.probe) |probe| try out.put(a, try out.field(&snapshot, "meta"), "probe", probe);
        if (options.points == null and options.grid != .legacy) try out.put(a, try out.field(&snapshot, "meta"), "grid", @tagName(options.grid));
        if (powers.len > 0) {
            var grants = out.array(a);
            for (powers) |entry| try out.add(a, &grants, entry.grant);
            try out.put(a, try out.field(&snapshot, "meta"), "powers", grants);
        }
        if (options.wave_overrides) |overrides| try out.put(a, try out.field(&snapshot, "meta"), "waveOverridesHash", try digest(a, overrides));
        if (event.metadata.exists()) try out.put(a, try out.field(&snapshot, "meta"), "boss", event.metadata);
        var models = try out.node(a, .{ .schema = 1, .patch = src.build, .version = src.version, .routing = routing, .binding = [_]Text{ geometry_hash, r.difficulty, r.mode }, .sellMultiplier = r.sell, .paidPrices = store.paid, .readyIn = out.object(), .towers = out.object(), .bloons = layers, .preGamePrep = k.prep, .seed = options.seed, .roundCash = waves.cash, .popIncome = waves.income, .excludedTowers = out.array(a), .mapDifficulty = map.difficulty, .source = "popcount-catalog", .terrain = layout.terrain, .placements = store.shapes, .progressiveDifficulty = true, .healthOverrides = r.overrides, .discounts = k.discounts, .free = k.free, .maxLives = r.max_lives, .bonusIncome = if (src.eq(r.mode, "Clicks")) 0 else r.income, .basePrices = store.prices, .shieldPerRound = k.recharge, .maxShield = k.max_shield, .snapshotHash = try digest(a, snapshot) });
        if (k.team) |ruleset| try out.put(a, &models, "teamKnowledge", ruleset);
        if (waves.freeplay.exists()) try out.put(a, &models, "freeplay", waves.freeplay);
        return .{ .authored_split = layout.authored_split, .snapshot = snapshot, .models = models, .towers = towers, .rules = r, .selection = k, .roster = roster, .powers = powers };
    }
};
