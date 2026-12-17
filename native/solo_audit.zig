//! Offline integration check for the installed solo roster. Each scenario
//! traverses the real compiler, archive reader and scheduler. Only the shield
//! is synthetic, so no unattended action or tower can hide a payout error.
const std = @import("std");
const assets = @import("assets.zig");
const data = @import("assets/data.zig");
const preset = @import("assets/preset.zig");
const ingest = @import("ingest.zig");
const sim = @import("sim/match.zig");
const graph = @import("catalog/catalog.zig");
const model = @import("catalog/model.zig");
const line = @import("offline/rollout.zig").line;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Text = []const u8;
const eq = @import("assets/source.zig").eq;

const Scenario = struct {
    difficulty: Text = "Medium",
    mode: Text = "Standard",
    hero: ?Text = null,
    first: ?u32 = null,
    last: ?u32 = null,

    fn run(s: Scenario, g: *const Game, a: Allocator, w: *Io.Writer) !void {
        const o = preset.Options{ .difficulty = s.difficulty, .mode = s.mode, .hero = s.hero, .start_round = s.first, .end_round = s.last, .map = "Cubism", .seed = 42 };
        var source = try preset.Setup.load(a, &g.models, &g.catalog, &g.scene, o);
        try @import("assets/compiler.zig").populate(a, &g.models, &source);
        var children = @import("ingest/units.zig").ChildAudit{};
        try children.inspect(a, source.models);
        for (children.gaps.keys(), children.gaps.values()) |name, count| {
            try line(w, .{ .scenario = s, .childBehavior = name, .count = count });
        }
        const models = try ingest.compile(a, source.snapshot, source.models);
        const bytes = try ingest.encode(a, &models);
        defer std.heap.page_allocator.free(bytes);
        const c = try ingest.archive.open(bytes);
        defer c.release();
        const report = try exercise(c);
        var unresolved: usize = 0;
        for (c.data.profiles) |p| if (p.remaining.len != 0) {
            unresolved += 1;
        };
        try line(w, .{ .scenario = s, .families = c.data.shop.len, .profiles = c.data.profiles.len, .gaps = unresolved, .childAttacks = children.inspected, .childGaps = children.gaps.count(), .start = c.data.start, .end = c.data.end, .cash = c.data.setup.cash, .lives = c.data.setup.lives, .result = report });
        if (unresolved != 0 or children.gaps.count() != 0) return error.IncompleteProfiles;
    }
};

const Game = struct {
    models: assets.Graph,
    catalog: data.Game,
    scene: data.Scene,
};

const Report = struct {
    ticks: u32,
    starts: u32,
    enemies: u32,
    cash: f64,
    leak: f64,
    simultaneous: usize,
};

fn exercise(c: *graph.Catalog) !Report {
    const initial = try sim.Match.create(c, 19);
    var current = initial;
    defer current.destroy();
    const d = current.data();
    var cash = d.setup.cash;
    var enemies: u32 = 0;
    for (d.rounds) |r| {
        cash += r.reward;
        for (r.groups) |g| enemies += g.count;
    }
    const shield = 1.0e12;
    current.shield = shield;
    try current.start();
    const overlap = eq(d.mode, "Apopalypse");
    if (overlap) {
        while (current.active and current.overlap.spawned == d.start) try current.advance(1, true);
        if (d.rounds.len > 1 and current.overlap.pending.items.len < 2) return error.MissingOverlap;
    } else try current.advance(30, true);
    const simultaneous = current.overlap.pending.items.len;
    const branch = try current.fork();
    errdefer if (current != branch) branch.destroy();
    // Change the parent preview and release its arena before using the fork.
    // A stale reference to any per-seed group or live entity fails here.
    try current.reset(321);
    current.destroy();
    current = branch;
    var starts: u32 = 1;
    while (true) {
        try current.advance(model.max_frames, true);
        if (current.active) return error.ScheduleStalled;
        if (current.phase == .victory) break;
        if (current.phase != .playing or starts >= c.data.rounds.len or overlap) return error.UnexpectedRoundEnd;
        try current.start();
        starts += 1;
    }
    if (current.cash != cash) return error.WrongRoundCash;
    if (current.next_bloon != c.data.setup.next_bloon + enemies) return error.WrongEmissionCount;
    if (current.number != c.data.end or current.lives != c.data.setup.lives) return error.WrongEndRound;
    if (current.rng.draws != 0) return error.WaveConsumedCombatRandom;
    const report = Report{ .ticks = current.tick, .starts = starts, .enemies = enemies, .cash = cash, .leak = shield - current.shield, .simultaneous = simultaneous };
    if (c.data.freeplay.first != 0) {
        try current.reset(19);
        current.shield = shield;
        while (current.phase == .playing) {
            try current.start();
            while (current.active) try current.advance(137, true);
        }
        if (current.tick != report.ticks or current.cash != report.cash or shield - current.shield != report.leak or current.next_bloon != c.data.setup.next_bloon + enemies) return error.FreeplayDiverged;
    }
    return report;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 3) return error.InvalidArguments;
    const game = try Io.Dir.cwd().openDir(io, args[2], .{});
    defer game.close(io);
    const catalog = try data.Game.load(a, io, game);
    const g = Game{ .catalog = catalog, .models = try assets.models(a, io, args[1], game), .scene = try data.Scene.load(a, io, game, &catalog, "Cubism") };
    var cases: std.ArrayList(Scenario) = .empty;
    for ([_]Text{ "Easy", "Medium", "Hard" }) |difficulty| {
        try cases.append(a, .{ .difficulty = difficulty });
        for ([_]Text{ "PrimaryOnly", "Deflation", "MilitaryOnly", "Reverse", "Apopalypse", "MagicOnly", "DoubleMoabHealth", "HalfCash", "AlternateBloonsRounds", "Impoppable", "Clicks" }) |mode| {
            if (@import("assets/rules.zig").valid(difficulty, mode)) try cases.append(a, .{ .difficulty = difficulty, .mode = mode });
        }
    }
    try cases.append(a, .{ .first = 138, .last = 300 });
    var heroes = try g.models.root().children("heroSet");
    while (try heroes.next()) |h| try cases.append(a, .{ .hero = try h.text("towerId") });
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    var buf: [65536]u8 = undefined;
    var file: Io.File.Writer = .init(.stdout(), io, &buf);
    const w = &file.interface;
    var failed: usize = 0;
    var seen: usize = 0;
    for (cases.items) |s| {
        if (args.len > 3) {
            const name = s.hero orelse if (s.last != null) "Freeplay" else if (eq(s.mode, "Standard")) s.difficulty else s.mode;
            for (args[3..]) |v| {
                if (eq(v, name) or (s.hero == null and eq(v, "modes")) or (s.hero != null and eq(v, "heroes"))) break;
            } else continue;
        }
        defer _ = scratch.reset(.retain_capacity);
        seen += 1;
        s.run(&g, scratch.allocator(), w) catch |e| {
            try line(w, .{ .scenario = s, .failure = @errorName(e) });
            failed += 1;
        };
        try w.flush();
    }
    if (seen == 0) return error.NoMatchingScenario;
    if (failed > 0) return error.SoloAuditFailed;
}
