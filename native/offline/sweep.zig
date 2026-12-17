//! Exercise every reachable profile and every directed upgrade edge. Each job
//! owns a tower family and an arena. Report order follows the immutable graph.
const std = @import("std");
const sim = @import("../sim/match.zig");
const graph = @import("../catalog/catalog.zig");
const probe = @import("probe.zig");
const observe = @import("../replay/observe.zig");
const Sites = @import("probe_sites.zig").Sites;
const Allocator = std.mem.Allocator;
const Name = []const u8;
const Match = sim.Match;
const Arena = std.heap.ArenaAllocator;
const PolicyAudit = @import("tactical.zig").Audit;

const Failure = struct {
    model: Name,
    stage: enum { placement, combat, upgrade, baseline, policy },
    differences: ?std.json.Value = null,
    @"error": Name,
    path: ?u32 = null,
};

const Row = struct {
    tower: Name,
    paths: []const u32,
    degree: ?u32 = null,
    engine: Name = "zig",
    ticks: u32 = 0,
    draws: u64 = 0,
    projectiles: u32 = 0,
    fires: u64 = 0,
    abilities: []const Name = &.{},
    pops: u64 = 0,
    damage: u64 = 0,
    forked: bool = false,
    fingerprint: Name = "",
    matched: ?bool = null,
};

const Observations = struct {
    rows: []?Row,
    profiles: []const graph.Profile,

    pub fn jsonStringify(list: Observations, w: *std.json.Stringify) !void {
        try w.beginObject();
        for (list.rows, list.profiles) |opt, *p| if (opt) |row| {
            try w.objectField(p.name);
            try w.write(row);
        };
        try w.endObject();
    }
};

// Exclude extern padding and allocation addresses from comparisons.
fn fingerprint(m: *Match) !u64 {
    var hash = std.hash.Wyhash.init(0);
    hash.update(try observe.state(m));
    const frame = try observe.Frame.read(m, true);
    inline for (.{ "fires", "draws", "next_shot", "next_bloon", "bloon_count", "shot_count" }) |k|
        hash.update(std.mem.asBytes(&@field(frame, k)));
    for (frame.bloons[0..frame.bloon_count]) |*b| {
        inline for (@typeInfo(observe.Enemy).@"struct".field_names) |k| hash.update(std.mem.asBytes(&@field(b, k)));
    }
    for (frame.shots[0..frame.shot_count]) |*p| {
        inline for (@typeInfo(observe.Shot).@"struct".field_names) |k| hash.update(std.mem.asBytes(&@field(p, k)));
    }
    return hash.final();
}

const Job = struct {
    source: *const Match,
    arena: Arena = .init(std.heap.page_allocator),
    rows: []?Row,
    shop: u32,
    frames: u32,
    checkpoint: u32,
    layers: []const u32,
    edges: usize = 0,
    failures: std.ArrayList(Failure) = .empty,
    fatal: ?anyerror = null,
    sites: Sites = undefined,
    investment: ?u32,
    reverse: bool,
    audit: ?PolicyAudit,

    fn fight(j: *Job, parent: *const Match, row: *Row) !void {
        const m = try parent.fork();
        defer m.destroy();
        try probe.wave(m, j.sites.distance, j.layers);
        if (j.audit) |*audit| audit.check(m) catch |err| {
            try j.failures.append(j.arena.allocator(), .{ .model = m.profile(&m.towers.items[0]).name, .stage = .policy, .@"error" = @errorName(err) });
        };
        const hero = m.profile(&m.towers.items[0]).hero;
        row.abilities = try probe.activateForm(m, j.arena.allocator(), j.reverse or (hero != null and hero.?.form != null));
        const fires = m.frames_fired;
        var fork: ?*Match = null;
        defer if (fork) |branch| branch.destroy();
        if (j.checkpoint > 0) {
            try m.advance(j.checkpoint, true);
            if (m.active) fork = try m.fork();
        }
        try m.advance(j.frames - j.checkpoint, true);
        const hash = try fingerprint(m);
        if (fork) |branch| {
            try branch.advance(j.frames - j.checkpoint, true);
            if (try fingerprint(branch) != hash) return error.ForkDiverged;
            row.forked = true;
        }
        const tower = m.tower(parent.towers.items[0].id) orelse return error.LostTower;
        row.ticks = m.tick - parent.tick;
        row.draws = m.rng.draws - parent.rng.draws;
        row.projectiles = m.next_shot - parent.next_shot;
        row.fires = m.frames_fired - fires;
        row.pops = tower.pops;
        row.damage = tower.damage;
        row.fingerprint = try std.fmt.allocPrint(j.arena.allocator(), "{x:0>16}", .{hash});
    }

    fn visit(j: *Job, parent: *const Match, id: u32, path: []const u32) !void {
        if (j.rows[id] != null) return;
        if (path.len > 32) return error.InvalidUpgradeGraph;
        const d = parent.data();
        const a = j.arena.allocator();
        const p = &d.profiles[id];
        if (p.shop != j.shop) return error.CrossFamilyUpgrade;
        j.rows[id] = .{ .tower = d.shop[j.shop].name, .paths = path };
        j.fight(parent, &j.rows[id].?) catch |err| {
            try j.failures.append(a, .{ .model = p.name, .stage = .combat, .@"error" = @errorName(err) });
        };
        if (p.hero) |h| if (h.form) |form| {
            if (j.rows[form] == null) {
                const branch = try parent.fork();
                defer branch.destroy();
                try @import("../towers/heroes/hero.zig").transform(branch, &branch.towers.items[0]);
                try j.visit(branch, form, path);
            }
        };
        for (p.upgrades) |edge| {
            const branch = try parent.fork();
            defer branch.destroy();
            j.sites.upgrade(branch, edge.path, edge.next) catch |err| {
                try j.failures.append(a, .{ .model = p.name, .stage = .upgrade, .path = edge.path, .@"error" = @errorName(err) });
                continue;
            };
            j.edges += 1;
            if (j.rows[edge.next] != null) continue;
            const child = try a.alloc(u32, path.len + 1);
            @memcpy(child[0..path.len], path);
            child[path.len] = edge.path;
            try j.visit(branch, edge.next, child);
        }
    }

    fn run(j: *Job) !void {
        const m = try j.source.fork();
        defer m.destroy();
        try probe.prepare(m);
        j.sites = try Sites.select(m.catalog, j.shop, j.arena.allocator());
        const base = m.data().shop[j.shop].base;
        // The sweep measures each profile, including levels skipped by the
        // first deployment. Use the same state as a hero bought after sale.
        m.hero_progress.placed = true;
        m.apply(.{ .op = @backingInt(sim.Op.place), .shop = j.shop, .pos = j.sites.pos }) catch |err| {
            return j.failures.append(j.arena.allocator(), .{ .model = m.data().profiles[base].name, .stage = .placement, .@"error" = @errorName(err) });
        };
        if (j.investment) |investment| {
            const next = m.data().shop[j.shop].paragon.?.next;
            Sites.ascend(m, investment) catch |err| {
                return j.failures.append(j.arena.allocator(), .{ .model = m.data().profiles[next].name, .stage = .upgrade, .@"error" = @errorName(err) });
            };
            j.edges += 1;
            try j.visit(m, next, &.{});
            j.rows[next].?.degree = m.towers.items[0].paragon.?.value.degree;
        } else try j.visit(m, base, &.{});
    }
};

const Queue = struct {
    next: std.atomic.Value(usize) = .init(0),
    jobs: []Job,

    fn work(q: *Queue) void {
        while (true) {
            const i = q.next.fetchAdd(1, .monotonic);
            if (i >= q.jobs.len) return;
            const job = &q.jobs[i];
            job.run() catch |err| {
                job.fatal = err;
            };
        }
    }

    fn run(q: *Queue, concurrency: usize) void {
        var threads: [15]std.Thread = undefined;
        var n: usize = 0;
        while (n + 1 < @min(q.jobs.len, concurrency, threads.len + 1)) : (n += 1) {
            threads[n] = std.Thread.spawn(.{ .stack_size = 8 * 1024 * 1024 }, work, .{q}) catch break;
        }
        q.work();
        for (threads[0..n]) |t| t.join();
    }
};

fn valid(c: *graph.Catalog, shop: u32) bool {
    if (shop >= c.data.shop.len or !c.data.shop[shop].available or c.data.shop[shop].remaining == 0) return false;
    for (c.grid[shop]) |site| if (site.valid) return true;
    return false;
}

fn selectLayers(d: *const graph.Definition, ids: *[16]u32, stress: bool) ![]const u32 {
    if (stress) {
        // Long-lived targets for channels, timed debuffs and late projectiles.
        // Use the catalog's own blimp variants and health, even in custom modes.
        const names = [_]Name{ "Bad", "ZomgFortified", "DdtFortifiedCamo", "Bad", "Zomg", "Bfb", "Moab", "Bad" };
        var count: usize = 0;
        for (names) |name| for (d.info, 0..) |*info, i| {
            if (!std.mem.eql(u8, info.name, name)) continue;
            ids[count] = @intCast(i);
            count += 1;
            break;
        };
        if (count == 0) return error.MissingBlimps;
        return ids[0..count];
    }
    const list = [_]Name{ "Red", "Blue", "Yellow", "Purple", "Black", "White", "Lead", "Zebra", "Rainbow", "Ceramic", "RedCamo", "GreenRegrow", "LeadFortified", "Moab", "Bfb" };
    var n: usize = 0;
    for (list) |name| {
        for (d.info, 0..) |*info, i| {
            if (std.mem.eql(u8, info.name, name)) {
                ids[n] = @intCast(i);
                n += 1;
                break;
            }
        }
    }
    if (n == 0) {
        for (d.info, 0..) |*item, i| {
            var at: usize = 0;
            while (at < n and std.mem.lessThan(u8, d.info[ids[at]].name, item.name)) at += 1;
            if (at == 8) continue;
            std.mem.copyBackwards(u32, ids[at + 1 .. n + 1], ids[at..n]);
            ids[at] = @intCast(i);
            n = @min(8, n + 1);
        }
    }
    if (n == 0) return error.EmptyProbe;
    return ids[0..n];
}

pub const Result = struct { json: []const u8, failures: usize };

const Node = @import("../ingest/json.zig").Node;
const schema = 5;
const Comparisons = struct {
    matched: usize = 0,
    mismatched: usize = 0,
    notCompared: usize,
    forks: usize,

    fn check(self: *Comparisons, a: Allocator, baseline: Node, checkpoint: u32, selected: []const Name, observed: Observations, failures: *std.ArrayList(Failure)) !void {
        const ref = try baseline.need("models");
        const fingerprints = try baseline.read(u32, "schema") == schema;
        // A different checkpoint changes which fights last long enough to
        // fork. It must leave the combat result and random stream unchanged.
        const same_split = try baseline.read(u32, "checkpoint") == checkpoint;
        var by_name: std.StringHashMapUnmanaged(usize) = .empty;
        for (observed.profiles, observed.rows, 0..) |p, row, i| {
            if (row != null) try by_name.put(a, p.name, i);
        }
        models: for (try ref.keys()) |name| {
            const old = ref.get(name);
            for (selected) |family| {
                if (old.get("tower").is(family)) break;
            } else continue :models;
            const index = by_name.get(name) orelse {
                try failures.append(a, .{ .model = name, .stage = .baseline, .@"error" = "MissingModel" });
                self.mismatched += 1;
                continue;
            };
            const row = &observed.rows[index].?;
            var changes: std.json.Value = .{ .object = .empty };
            inline for (.{ "ticks", "draws", "fires", "abilities", "pops", "damage", "projectiles", "forked", "paths", "fingerprint" }) |key| {
                if ((!std.mem.eql(u8, key, "fingerprint") or fingerprints) and
                    (!std.mem.eql(u8, key, "forked") or same_split))
                {
                    const prev = old.get(key).v;
                    const now = try std.json.Stringify.valueAlloc(a, @field(row, key), .{});
                    if (!std.mem.eql(u8, now, try std.json.Stringify.valueAlloc(a, prev, .{}))) {
                        var pair: std.json.Value = .{ .array = try std.json.Array.initCapacity(a, 2) };
                        pair.array.appendAssumeCapacity(prev);
                        pair.array.appendAssumeCapacity((try Node.parse(a, now)).v);
                        try changes.object.put(a, key, pair);
                    }
                }
            }
            self.notCompared -= 1;
            row.matched = changes.object.count() == 0;
            if (row.matched.?) {
                self.matched += 1;
            } else {
                self.mismatched += 1;
                try failures.append(a, .{ .model = name, .stage = .baseline, .@"error" = "DifferentResult", .differences = changes });
            }
        }
        if (self.matched + self.mismatched == 0) return error.NoSharedTower;
    }
};

pub const Options = struct {
    frames: u32 = 598,
    checkpoint: u32 = 106,
    jobs: u32 = 0,
    shops: []const u32 = &.{},
    baseline: ?Node = null,
    investment: ?u32 = null,
    stress: bool = false,
    reverse: bool = false,
    policy: bool = false,

    pub fn parse(a: Allocator, io: std.Io, d: *const graph.Definition, args: []const Name) !Options {
        var opts = Options{};
        var shops: std.ArrayList(u32) = .empty;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const key = args[i];
            if (!std.mem.startsWith(u8, key, "--")) {
                for (d.shop, 0..) |item, j| {
                    if (!std.mem.eql(u8, item.name, key)) continue;
                    try shops.append(a, @intCast(j));
                    break;
                } else return error.UnknownShop;
                continue;
            }
            if (std.mem.eql(u8, key, "--stress")) {
                opts.stress = true;
                continue;
            }
            if (std.mem.eql(u8, key, "--policy")) {
                opts.policy = true;
                continue;
            }
            if (std.mem.eql(u8, key, "--reverse")) {
                opts.reverse = true;
                continue;
            }
            if (std.mem.eql(u8, key, "--paragons")) {
                if (opts.investment == null) opts.investment = 0;
                continue;
            }
            i += 1;
            if (i == args.len) return error.InvalidArguments;
            if (std.mem.eql(u8, key, "--baseline")) {
                if (opts.baseline != null) return error.InvalidArguments;
                const bytes = try std.Io.Dir.cwd().readFileAlloc(io, args[i], a, .limited(64 * 1024 * 1024));
                opts.baseline = try Node.parse(a, bytes);
                continue;
            }
            const n = try std.fmt.parseInt(u32, args[i], 10);
            if (std.mem.eql(u8, key, "--investment")) {
                if (n >= 1_000_000_000) return error.InvalidInvestment;
                opts.investment = n;
            } else if (std.mem.eql(u8, key, "--frames")) opts.frames = n else if (std.mem.eql(u8, key, "--checkpoint")) opts.checkpoint = n else if (std.mem.eql(u8, key, "--jobs")) opts.jobs = n else return error.InvalidArguments;
        }
        opts.shops = shops.items;
        if (opts.baseline) |b| {
            // Schemas 3–5 allow changes to compiled models, holding the
            // scenario fixed. Schema 2 has only the model input hash.
            const version = try b.read(u32, "schema");
            if (try b.get("investment").decode(a, ?u32) != opts.investment) return error.IncompatibleBaseline;
            const same_input = if (version == 2) b.get("modelsHash").is(d.models_hash) else b.get("snapshotHash").is(d.snapshot_hash);
            if (version < 2 or version > schema or !same_input or !b.get("map").is(d.map) or
                !b.get("workload").is(if (opts.stress) "blimps" else "synthetic") or try b.value(bool, "reverse", false) != opts.reverse or (try b.items("failures")).len > 0 or
                try b.read(u32, "frames") != opts.frames or try b.read(u32, "checkpoint") >= opts.frames) return error.IncompatibleBaseline;
        }
        return opts;
    }
};

pub fn run(m: *Match, opts: Options) !Result {
    const frames = opts.frames;
    const checkpoint = opts.checkpoint;
    const shops = opts.shops;
    const concurrency = opts.jobs;
    const d = m.data();
    if (frames == 0 or frames > 3600 or checkpoint >= frames or shops.len > d.shop.len) return error.InvalidProbe;
    if (m.towers.items.len > 0 or m.phase != .playing or m.active or m.number - d.start >= d.rounds.len) return error.ExpectedEmptyMatch;
    _ = m.output.reset(.retain_capacity);
    const a = m.output.allocator();
    var jobs: std.ArrayList(Job) = .empty;
    defer for (jobs.items) |*j| j.arena.deinit();
    var selected: std.ArrayList(Name) = .empty;
    var pending: std.ArrayList(u32) = .empty;
    var ids: [16]u32 = undefined;
    const layers = try selectLayers(d, &ids, opts.stress);
    const rows = try a.alloc(?Row, d.profiles.len);
    @memset(rows, null);
    var bypassed_levels: ?u32 = null;
    for (0..if (shops.len == 0) d.shop.len else shops.len) |i| {
        const id: u32 = if (shops.len > 0) shops[i] else @intCast(i);
        if (!valid(m.catalog, id)) {
            if (shops.len > 0) return error.UnavailableTower;
            continue;
        }
        if (shops.len > 0 and std.mem.findScalar(u32, shops[0..i], id) != null) return error.DuplicateTower;
        if (opts.investment != null and d.shop[id].paragon == null) {
            if (shops.len != 0) return error.NoParagon;
            continue;
        }
        if (d.profiles[d.shop[id].base].hero) |h| if (h.levels > 0) {
            bypassed_levels = h.levels;
        };
        try selected.append(a, d.shop[id].name);
        try pending.append(a, if (opts.investment != null) d.shop[id].paragon.?.next else d.shop[id].base);
        try jobs.append(a, .{ .source = m, .shop = id, .rows = rows, .frames = frames, .checkpoint = checkpoint, .layers = layers, .investment = opts.investment, .reverse = opts.reverse, .audit = if (opts.policy) .{} else null });
    }
    if (jobs.items.len == 0) return error.NoValidSites;
    const reached = try a.alloc(bool, rows.len);
    @memset(reached, false);
    var reachable: usize = 0;
    while (pending.pop()) |id| {
        if (reached[id]) continue;
        reached[id] = true;
        reachable += 1;
        if (d.profiles[id].hero) |h| if (h.form) |form| try pending.append(a, form);
        for (d.profiles[id].upgrades) |edge| try pending.append(a, edge.next);
    }
    var queue = Queue{ .jobs = jobs.items };
    queue.run(if (concurrency == 0) 4 else concurrency);
    var failures: std.ArrayList(Failure) = .empty;
    var edges: usize = 0;
    var policy: PolicyAudit = .{};
    for (jobs.items) |*j| {
        if (j.audit) |audit| policy.merge(audit);
        if (j.fatal) |err| return err;
        edges += j.edges;
        try failures.appendSlice(a, j.failures.items);
    }
    var visited: usize = 0;
    var fired: usize = 0;
    var forks: usize = 0;
    var executed: usize = 0;
    var activations: usize = 0;
    var unique: std.StringHashMapUnmanaged(void) = .empty;
    for (rows) |opt| if (opt) |row| {
        visited += 1;
        executed += @intFromBool(row.fingerprint.len != 0);
        fired += @intFromBool(row.fires > 0);
        forks += @intFromBool(row.forked);
        activations += row.abilities.len;
        for (row.abilities) |name| try unique.put(a, name, {});
    };
    if (visited != reachable and failures.items.len == 0) return error.IncompleteSweep;
    const observations = Observations{ .rows = rows, .profiles = d.profiles };
    var comparisons = Comparisons{ .notCompared = visited, .forks = forks };
    if (opts.baseline) |b| try comparisons.check(a, b, checkpoint, selected.items, observations, &failures);
    const report = .{
        .schema = schema,
        .workload = @as(Name, if (opts.stress) "blimps" else "synthetic"),
        .reverse = opts.reverse,
        .investment = opts.investment,
        .bypassedHeroInjectionLevels = bypassed_levels,
        .map = d.map,
        .frames = frames,
        .checkpoint = checkpoint,
        .snapshotHash = d.snapshot_hash,
        .modelsHash = d.models_hash,
        .selected = selected.items,
        .engines = .{ .zig = executed },
        .comparisons = comparisons,
        .policy = if (opts.policy) policy.summary() else null,
        .summary = .{ .visited = visited, .reachable = reachable, .upgrades = edges, .failures = failures.items.len, .fired = fired, .activations = activations, .uniqueAbilities = unique.count() },
        .models = observations,
        .failures = failures.items,
    };
    return .{ .json = try std.json.Stringify.valueAlloc(a, report, .{ .emit_null_optional_fields = false }), .failures = failures.items.len };
}
