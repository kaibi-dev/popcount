//! Publish only verified, terminal episodes. Workers own independent arenas,
//! so scheduling never changes filenames, group assignment or manifest order.
const std = @import("std");
const Io = std.Io;
const Text = []const u8;
const Allocator = std.mem.Allocator;
const heap = std.heap.page_allocator;
const Catalog = @import("../catalog/catalog.zig").Catalog;
const archive = @import("../catalog/archive.zig");
const rollout = @import("rollout.zig");
const sha256 = @import("../assets/source.zig").sha256;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Pool = @import("lanes.zig").Pool(Work);
const Split = enum { train, validation };
const Policy = enum { greedy, plan, tactical };

const Options = struct {
    first: i32,
    count: u32,
    files: []const Text,
    jobs: u32 = 1,
    holdout: ?Text = null,
    policy: Policy = .greedy,
    script: ?Text = null,

    fn parse(a: Allocator, io: Io, args: []const Text) !Options {
        if (args.len < 4) return error.InvalidArguments;
        const first = try std.fmt.parseInt(i32, args[1], 10);
        const count = try std.fmt.parseInt(u32, args[2], 10);
        const last = @as(i64, first) + count - 1;
        if (count == 0 or last > std.math.maxInt(i32)) return error.InvalidSeedRange;
        // System.Random treats opposite signs alike and clamps minInt.
        if ((first < 0 and last > 0) or (first == std.math.minInt(i32) and count > 1)) return error.DuplicateSeed;
        var opts = Options{ .first = first, .count = count, .files = &.{} };
        var files: std.ArrayList(Text) = .empty;
        var i: usize = 3;
        while (i < args.len) : (i += 1) {
            const key = args[i];
            if (!std.mem.startsWith(u8, key, "--")) {
                try files.append(a, key);
            } else if (std.mem.eql(u8, key, "--plan") and opts.policy == .greedy) {
                opts.policy = .plan;
            } else {
                i += 1;
                if (i == args.len) return error.InvalidArguments;
                if (std.mem.eql(u8, key, "--jobs")) {
                    opts.jobs = try std.fmt.parseInt(u32, args[i], 10);
                    if (opts.jobs == 0 or opts.jobs > Pool.max_jobs) return error.InvalidConcurrency;
                } else if (std.mem.eql(u8, key, "--holdout") and opts.holdout == null) {
                    opts.holdout = args[i];
                } else if (std.mem.eql(u8, key, "--script") and opts.policy == .greedy) {
                    opts.policy = .tactical;
                    opts.script = try Io.Dir.cwd().readFileAlloc(io, args[i], a, .limited(4 * 1024 * 1024));
                } else return error.InvalidArguments;
            }
        }
        opts.files = files.items;
        if (opts.files.len == 0 or opts.files.len * count > 100000) return error.InvalidDatasetSize;
        if (if (opts.holdout != null) opts.files.len < 2 else count < 2) return error.EmptySplit;
        return opts;
    }

    fn split(opts: Options, map: Text, index: usize) Split {
        const reserved = if (opts.holdout) |name| std.ascii.eqlIgnoreCase(map, name) else index >= opts.count - ((opts.count + 4) / 5);
        return if (reserved) .validation else .train;
    }
};

const Scenario = struct {
    map: Text,
    mode: Text,
    start: u32,
    end: u32,
    rounds: usize,
    snapshot: Text,
    models: Text,
    catalogSha256: [64]u8,
};

const Episode = struct {
    scenario: usize,
    split: Split,
    seed: i32,
    trace: Text,
    labels: Text,
    rows: usize = 0,
    result: rollout.Result = undefined,
    traceSha256: [64]u8 = undefined,
    labelsSha256: [64]u8 = undefined,
    trajectorySha256: [64]u8 = undefined,

    fn remove(e: Episode, dir: Io.Dir, io: Io) void {
        if (e.rows == 0) return;
        dir.deleteFile(io, e.trace) catch {};
        dir.deleteFile(io, e.labels) catch {};
    }
};

const Work = struct {
    io: Io,
    dir: Io.Dir,
    catalog: *Catalog,
    options: Options,
    episodes: []Episode,
    failures: []?anyerror,
    next: std.atomic.Value(usize) = .init(0),

    pub fn run(work: *Work) void {
        while (true) {
            const i = work.next.fetchAdd(1, .monotonic);
            if (i >= work.episodes.len) return;
            work.record(&work.episodes[i]) catch |err| {
                work.failures[i] = err;
                work.next.store(work.episodes.len, .monotonic);
                return;
            };
        }
    }

    fn record(work: *Work, e: *Episode) !void {
        var arena = std.heap.ArenaAllocator.init(heap);
        defer arena.deinit();
        const a = arena.allocator();
        const c = work.catalog;
        const t = if (work.options.script) |script| try rollout.Trace.timedWithSeed(c, a, script, e.seed) else try rollout.Trace.record(c, a, e.seed, work.options.policy == .plan);
        switch (t.result.phase) {
            .playing => return error.NonterminalEpisode,
            .victory => if (t.result.round != c.data.end or t.result.lives <= 0) return error.InvalidOutcome,
            .defeat => if (t.result.lives > 0) return error.InvalidOutcome,
        }
        const bytes = try std.json.Stringify.valueAlloc(a, t, .{ .emit_null_optional_fields = false });
        // Verify the serialized command table too, including optional wire fields.
        const trace = try std.json.parseFromSliceLeaky(rollout.Trace, a, bytes, .{});
        const file = try work.dir.createFile(work.io, e.labels, .{ .exclusive = true });
        errdefer work.dir.deleteFile(work.io, e.labels) catch {};
        defer file.close(work.io);
        var buf: [65536]u8 = undefined;
        var hash_buf: [65536]u8 = undefined;
        var file_out: Io.File.Writer = .init(file, work.io, &buf);
        var hashed = file_out.interface.hashed(Sha256.init(.{}), &hash_buf);
        try trace.labels(c, a, &hashed.writer);
        try hashed.writer.flush();
        try file_out.interface.flush();
        e.labelsSha256 = std.fmt.bytesToHex(hashed.hasher.finalResult(), .lower);
        e.traceSha256 = sha256(bytes);
        e.trajectorySha256 = sha256(try std.json.Stringify.valueAlloc(a, trace.steps, .{ .emit_null_optional_fields = false }));
        try writeNew(work.dir, work.io, e.trace, bytes);
        e.result = trace.result;
        e.rows = trace.steps.len;
    }
};

fn writeNew(dir: Io.Dir, io: Io, path: Text, bytes: Text) !void {
    const f = try dir.createFile(io, path, .{ .exclusive = true });
    errdefer dir.deleteFile(io, path) catch {};
    defer f.close(io);
    try f.writeStreamingAll(io, bytes);
}

const Totals = struct {
    episodes: usize = 0,
    rows: usize = 0,
    uniqueTrajectories: usize = 0,
    victories: usize = 0,
    defeats: usize = 0,
    fn add(t: *Totals, e: Episode) void {
        t.episodes += 1;
        t.rows += e.rows;
        t.victories += @intFromBool(e.result.phase == .victory);
        t.defeats += @intFromBool(e.result.phase == .defeat);
    }
};

pub fn generate(a: Allocator, io: Io, args: []const Text, w: *Io.Writer) !void {
    const opts = try Options.parse(a, io, args);
    const output = args[0];
    const cwd = Io.Dir.cwd();
    const begin = Io.Clock.awake.now(io);
    const pending = try std.fmt.allocPrint(a, "{s}.partial", .{output});
    if (cwd.access(io, output, .{})) |_| return error.PathAlreadyExists else |err| if (err != error.FileNotFound) return err;
    const scenarios = try a.alloc(Scenario, opts.files.len);
    const episodes = try a.alloc(Episode, scenarios.len * opts.count);
    const failures = try a.alloc(?anyerror, opts.count);
    const jobs = @min(opts.jobs, opts.count);
    const pool = try Pool.create(jobs - 1);
    defer pool.destroy();
    var train = Totals{};
    var validation = Totals{};
    var seen: std.AutoHashMapUnmanaged([64]u8, std.EnumSet(Split)) = .empty;
    var repeated: usize = 0;
    {
        try cwd.createDir(io, pending, .default_dir);
        errdefer cwd.deleteDir(io, pending) catch {};
        const dir = try cwd.openDir(io, pending, .{});
        defer dir.close(io);
        var initialized: usize = 0;
        errdefer for (episodes[0..initialized]) |e| e.remove(dir, io);
        for (opts.files, scenarios, 0..) |path, *s, i| {
            const bytes = try cwd.readFileAlloc(io, path, heap, .limited(512 * 1024 * 1024));
            defer heap.free(bytes);
            const c = try archive.open(bytes);
            defer c.release();
            const d = &c.data;
            for (scenarios[0..i]) |prior| if (std.mem.eql(u8, prior.snapshot, d.snapshot_hash) and std.mem.eql(u8, prior.models, d.models_hash)) return error.DuplicateScenario;
            s.* = .{
                .map = try a.dupe(u8, d.map),
                .mode = try a.dupe(u8, d.mode),
                .start = d.start,
                .end = d.end,
                .rounds = d.rounds.len,
                .snapshot = try a.dupe(u8, d.snapshot_hash),
                .models = try a.dupe(u8, d.models_hash),
                .catalogSha256 = sha256(bytes),
            };
            const batch = episodes[initialized..][0..opts.count];
            for (batch, 0..) |*e, k| {
                const split = opts.split(d.map, k);
                const name = try std.fmt.allocPrint(a, "{s}-{d:0>6}.json", .{ @tagName(split), initialized });
                e.* = .{ .scenario = i, .split = split, .seed = opts.first + @as(i32, @intCast(k)), .trace = name, .labels = try std.fmt.allocPrint(a, "{s}l", .{name}) };
                initialized += 1;
            }
            @memset(failures, null);
            var work = Work{ .io = io, .dir = dir, .catalog = c, .options = opts, .episodes = batch, .failures = failures };
            pool.dispatch(&work, batch.len);
            for (batch, failures) |e, failure| {
                if (failure) |err| {
                    std.log.err("Failed {s} seed {d}", .{ s.map, e.seed });
                    return err;
                }
                if (e.rows == 0) continue;
                const prev = try seen.getOrPut(a, e.trajectorySha256);
                const split = if (e.split == .train) &train else &validation;
                split.add(e);
                if (!prev.found_existing) prev.value_ptr.* = .empty;
                if (!prev.value_ptr.contains(e.split)) {
                    if (prev.found_existing) repeated += 1;
                    split.uniqueTrajectories += 1;
                    prev.value_ptr.insert(e.split);
                }
            }
        }
        if (train.episodes == 0 or validation.episodes == 0) return error.EmptySplit;
        if (train.episodes + validation.episodes != episodes.len) return error.MissingEpisode;
        const manifest = try std.json.Stringify.valueAlloc(a, .{
            .schema = 1,
            .abi = 4,
            .labelSchema = if (opts.policy == .tactical) @as(u32, 3) else @as(u32, 2),
            .source = "offline",
            .policy = opts.policy,
            .scriptSha256 = if (opts.script) |v| sha256(v) else null,
            .firstSeed = opts.first,
            .seedCount = opts.count,
            .splitBy = if (opts.holdout != null) @as(Text, "map") else "seed",
            .holdout = opts.holdout,
            .train = train,
            .validation = validation,
            .repeatedAcrossSplits = repeated,
            .scenarios = scenarios,
            .episodes = episodes,
        }, .{ .emit_null_optional_fields = false });
        try writeNew(dir, io, "manifest.json", manifest);
        errdefer dir.deleteFile(io, "manifest.json") catch {};
        try cwd.renamePreserve(pending, cwd, output, io);
    }
    const elapsed = begin.durationTo(Io.Clock.awake.now(io)).toNanoseconds();
    try rollout.line(w, .{ .directory = output, .train = train, .validation = validation, .repeatedAcrossSplits = repeated, .jobs = jobs, .seconds = @as(f64, @floatFromInt(elapsed)) * 1e-9 });
}
