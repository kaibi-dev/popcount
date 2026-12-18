//! Standalone offline driver. No game process or scripting runtime required.
const std = @import("std");
const Io = std.Io;
const graph = @import("catalog/catalog.zig");
const archive = @import("catalog/archive.zig");
const assets = @import("assets.zig");
const rollout = @import("offline/rollout.zig");
const decisions = @import("actions/decisions.zig");
const line = rollout.line;

const usage =
    \\popcount schema DUMP GAME OUT       recover and verify the model layout
    \\popcount models LAYOUT GAME [--tree] [PATH...]  inspect linked model records
    \\popcount scenes GAME [MAP]          list map components and unsupported behaviors
    \\popcount assemble LAYOUT GAME MAP OUT [--difficulty NAME] [--mode NAME]
    \\                  [--hero NAME] [--seed INT] [--knowledge ID|all]... [--roster FILE] [--export NEW_DIR]
    \\                  [--start-round N] [--end-round N] [--waves FILE] [--power NAME COUNT]...
    \\                  [--probe FILE]     private initial conditions, replaces round flags
    \\                  [--grid wide|compact|legacy] [--boss NAME [--elite]]
    \\popcount roster SNAPSHOT OBSERVER OUT   export tower and upgrade unlocks
    \\popcount audit-models LAYOUT GAME MAP OBSERVER [--snapshot FILE] [--source] [--strict]
    \\popcount import-models SNAPSHOT OBSERVER OUT [SETTINGS]
    \\popcount pack SNAPSHOT MODELS OUT   compile .pcat from local JSON exports
    \\popcount inspect CATALOG
    \\popcount waves CATALOG [SEED]       print one preview per round as JSONL
    \\popcount coverage CATALOG            check reachable profiles and damage gaps
    \\popcount simulate CATALOG SCRIPT     run a timed BloonsAgent plan offline
    \\popcount tactical CATALOG SCRIPT     record a timed policy trace
    \\popcount plan CATALOG [SEED]         write an upgrade-planning episode
    \\popcount sweep CATALOG [FAMILY...]  test upgrades and mid-round forks
    \\               [--frames N] [--checkpoint N] [--jobs N] [--baseline REPORT]
    \\               [--paragons] [--investment CASH] [--stress] [--reverse] [--policy]
    \\popcount run CATALOG [SEED]          write a greedy episode to stdout
    \\popcount verify CATALOG TRACE [--checkpoint FRAME]  check every decision boundary
    \\popcount compare CATALOG TRACE [FRAMES] [--events FIRST[:LAST[:SHOT]]]  validate agent or private engine evidence
    \\popcount compare-suite MANIFEST [--jobs N]  replay cases, emit JSONL in manifest order
    \\popcount live-labels CATALOG TRACE FRAMES  emit checked demonstrations
    \\popcount labels CATALOG TRACE        emit verified decision rows as JSONL
    \\popcount dataset NEW_DIR FIRST_SEED COUNT CATALOG... [--holdout MAP]
    \\                 [--plan | --script PROGRAM] [--jobs N]
    \\popcount bench CATALOG [LANES] [--jobs N]   benchmark seeded episodes
    \\
;

const Mode = enum { simulate, tactical, inspect, waves, coverage, plan, run, verify, labels, bench, sweep, compare, @"live-labels" };

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    var buffer: [65536]u8 = undefined;
    var file: Io.File.Writer = .init(.stdout(), io, &buffer);
    const w = &file.interface;
    if (args.len == 1 or std.mem.eql(u8, args[1], "--help")) {
        try w.writeAll(usage);
        return w.flush();
    }
    if (isAssetCommand(args[1])) {
        if (@import("builtin").output_mode != .Obj) return assetCommand(init, args, w);
        const raw = init.minimal.args.vector;
        const env = if (windows) null else init.minimal.environ.block.slice.ptr;
        if (popcount_assets_cli(raw.len, raw.ptr, env)) |message| {
            std.debug.print("error: {s}\n", .{message});
            std.process.exit(1);
        }
        return;
    }
    if (std.mem.eql(u8, args[1], "dataset")) {
        try @import("offline/dataset.zig").generate(a, io, args[2..], w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "compare-suite")) {
        if (args.len != 3 and (args.len != 5 or !std.mem.eql(u8, args[3], "--jobs"))) return error.InvalidArguments;
        const jobs = if (args.len == 5) try std.fmt.parseInt(u32, args[4], 10) else 1;
        if (jobs == 0) return error.InvalidArguments;
        return @import("replay/comparison_suite.zig").run(a, io, args[2], jobs, w);
    }
    const mode = std.meta.stringToEnum(Mode, args[1]) orelse return error.UnknownMode;
    const live_labels = mode == .@"live-labels";
    const diagnostics = mode == .compare and args.len >= 6 and std.mem.eql(u8, args[args.len - 2], "--events");
    const inputs = if (diagnostics) args[0 .. args.len - 2] else args;
    if (live_labels and args.len != 5) return error.InvalidArguments;
    if (mode == .sweep) {
        if (args.len < 3) return error.InvalidArguments;
    } else if (mode == .bench) {
        if (args.len < 3 or args.len > 6 or (args.len >= 5 and !std.mem.eql(u8, args[args.len - 2], "--jobs"))) return error.InvalidArguments;
    } else if (mode == .verify) {
        if (args.len != 4 and !(args.len == 6 and std.mem.eql(u8, args[4], "--checkpoint"))) return error.InvalidArguments;
    } else if (mode == .compare or live_labels) {
        if (inputs.len < 4 or inputs.len > 5) return error.InvalidArguments;
    } else if (args.len < 3 or args.len > 4 or ((mode == .inspect or mode == .coverage) and args.len != 3) or
        ((mode == .labels or mode == .simulate or mode == .tactical) and args.len != 4)) return error.InvalidArguments;
    const cwd = Io.Dir.cwd();
    const start = Io.Clock.awake.now(io);
    const bytes = try cwd.readFileAlloc(io, args[2], std.heap.page_allocator, .limited(512 * 1024 * 1024));
    var metadata: []const u8 = "";
    const c = archive.openWithMetadata(bytes, if (mode == .compare or live_labels) &metadata else null) catch |err| {
        std.heap.page_allocator.free(bytes);
        return err;
    };
    std.heap.page_allocator.free(bytes);
    defer c.release();
    const d = &c.data;
    const loaded = Io.Clock.awake.now(io);
    switch (mode) {
        .simulate, .tactical => {
            const bytes_in = try cwd.readFileAlloc(io, args[3], a, .limited(4 * 1024 * 1024));
            if (mode == .tactical) {
                try line(w, try rollout.Trace.timed(c, a, bytes_in));
            } else try @import("offline/micro.zig").simulate(a, c, bytes_in, w);
        },
        .compare, .@"live-labels" => {
            const calibration = @import("replay/calibration.zig");
            var progress = calibration.Progress{};
            const events = @import("sim/events.zig");
            var trace_buffer: events.Buffer = undefined;
            if (diagnostics) trace_buffer = try events.Buffer.init(a, args[args.len - 1]);
            const result = calibration.compare(a, io, c, metadata, args[3], if (inputs.len == 5) args[4] else null, if (live_labels) w else null, &progress, if (diagnostics) &trace_buffer else null, .{});
            if (diagnostics) {
                for (trace_buffer.boundaries[0..trace_buffer.used]) |row| try line(w, .{ .boundary = row });
                for (trace_buffer.rows[0..trace_buffer.count]) |row| try line(w, .{ .tick = row.tick, .event = row });
                try line(w, .{ .tick = trace_buffer.tick, .events = trace_buffer.count, .dropped = trace_buffer.dropped });
                try w.flush();
            }
            const report = try result;
            if (!live_labels) try line(w, report);
        },
        .waves => try @import("offline/preview.zig").write(c, if (args.len == 4) try std.fmt.parseInt(i32, args[3], 10) else null, w),
        .inspect => {
            var upgrades: usize = 0;
            var abilities: usize = 0;
            var gaps: usize = 0;
            for (d.profiles) |*p| {
                upgrades += p.upgrades.len;
                abilities += p.abilities.len;
                gaps += @intFromBool(p.remaining.len != 0);
            }
            try line(w, .{
                .map = d.map,
                .mode = d.mode,
                .snapshot = d.snapshot_hash,
                .models = d.models_hash,
                .start = d.start,
                .end = d.end,
                .rounds = d.rounds.len,
                .firstGeneratedRound = if (d.freeplay.first == 0) null else d.freeplay.first,
                .paths = d.lanes,
                .towers = d.shop.len,
                .profiles = d.profiles.len,
                .upgrades = upgrades,
                .abilities = abilities,
                .layers = d.info.len,
                .profilesWithGaps = gaps,
            });
        },
        .coverage => {
            const m = try @import("sim/match.zig").Match.create(c, null);
            defer m.destroy();
            try w.writeAll(try @import("offline/potential.zig").coverage(m));
            try w.writeByte('\n');
        },
        .sweep => {
            const m = try @import("sim/match.zig").Match.create(c, null);
            defer m.destroy();
            const sweep = @import("offline/sweep.zig");
            const report = try sweep.run(m, try sweep.Options.parse(a, io, d, args[3..]));
            try w.writeAll(report.json);
            try w.writeByte('\n');
            try w.flush();
            if (report.failures != 0) return error.ProbeFailure;
        },
        .run, .plan => {
            const seed = if (args.len == 4) try std.fmt.parseInt(i32, args[3], 10) else d.setup.seed;
            try line(w, try rollout.Trace.record(c, a, seed, mode == .plan));
        },
        .verify, .labels => {
            const json = try cwd.readFileAlloc(io, args[3], a, .limited(64 * 1024 * 1024));
            const t = try std.json.parseFromSliceLeaky(rollout.Trace, a, json, .{});
            if (mode == .labels) {
                try t.labels(c, a, w);
            } else if (args.len == 6) {
                const frame = try std.fmt.parseInt(u32, args[5], 10);
                const count = try t.checkpoints(c, a, frame);
                try line(w, .{ .verified = t.steps.len, .checkpoint = frame, .forks = count, .result = t.result });
            } else {
                try t.verify(c, a);
                try line(w, .{ .verified = t.steps.len, .result = t.result });
            }
        },
        .bench => {
            const n = if (args.len == 4 or args.len == 6) try std.fmt.parseInt(u32, args[3], 10) else 4;
            const jobs = if (args.len >= 5) try std.fmt.parseInt(u32, args[args.len - 1], 10) else 1;
            if (n == 0 or n > 4096) return error.InvalidBatchSize;
            const seeds = try a.alloc(i32, n);
            for (seeds, 0..) |*seed, i| seed.* = d.setup.seed +% @as(i32, @intCast(i));
            const batch = try decisions.Batch.create(c, seeds);
            defer batch.destroy();
            try batch.setJobs(jobs);
            var digest = std.hash.Wyhash.init(0);
            const indices = try a.alloc(u32, n);
            var actions: usize = 0;
            var rounds: usize = 0;
            var legal: usize = 0;
            for (0..16385) |_| {
                var active = false;
                for (batch.views, indices) |*view, *index| {
                    index.* = view.greedy;
                    digest.update(std.mem.asBytes(&view.global));
                    digest.update(std.mem.sliceAsBytes(view.towers[0..view.tower_count]));
                    digest.update(std.mem.asBytes(&view.count));
                    digest.update(std.mem.asBytes(&view.greedy));
                    if (view.count == 0) continue;
                    digest.update(std.mem.asBytes(&view.choices[view.greedy]));
                    active = true;
                    actions += 1;
                    rounds += @intFromBool(view.actions[view.greedy].op == @backingInt(@import("sim/match.zig").Op.start));
                    legal += view.count;
                }
                if (!active) break;
                try batch.step(indices);
            } else return error.DecisionLimit;
            const end = Io.Clock.awake.now(io);
            var ticks: u64 = 0;
            var victories: u32 = 0;
            var defeats: u32 = 0;
            for (batch.matches) |m| {
                ticks += m.tick - d.setup.tick;
                digest.update(std.mem.asBytes(&m.rng.draws));
                digest.update(std.mem.asBytes(&m.frames_fired));
                digest.update(std.mem.asBytes(&m.next_bloon));
                digest.update(std.mem.asBytes(&m.next_shot));
                victories += @intFromBool(m.phase == .victory);
                defeats += @intFromBool(m.phase == .defeat);
            }
            const seconds = @as(f64, @floatFromInt(loaded.durationTo(end).toNanoseconds())) * 1e-9;
            try line(w, .{
                .lanes = n,
                .jobs = batch.jobs(),
                .decisionHash = try std.fmt.allocPrint(a, "{x:0>16}", .{digest.final()}),
                .decisions = actions,
                .legal = legal,
                .rounds = rounds,
                .ticks = ticks,
                .victories = victories,
                .defeats = defeats,
                .previewExhausted = n - victories - defeats,
                .loadSeconds = @as(f64, @floatFromInt(start.durationTo(loaded).toNanoseconds())) * 1e-9,
                .simulationSeconds = seconds,
                .ticksPerSecond = @as(f64, @floatFromInt(ticks)) / @max(1e-9, seconds),
            });
        },
    }
    try w.flush();
}

// Only the original OS argument and environment vectors cross the object
// boundary. Each object owns its I/O, allocator, and Zig error set.
const windows = @import("builtin").os.tag == .windows;
const Arg = if (windows) u16 else [*:0]const u8;
const Env = ?[*:null]const ?[*:0]const u8;
extern fn popcount_assets_cli(len: usize, argv: [*]const Arg, env: Env) ?[*:0]const u8;

fn isAssetCommand(name: []const u8) bool {
    for ([_][]const u8{ "schema", "models", "scenes", "assemble", "roster", "audit-models", "import-models", "pack" }) |cmd| {
        if (std.mem.eql(u8, name, cmd)) return true;
    }
    return false;
}

pub fn assetMain(len: usize, argv: [*]const Arg, env: Env) callconv(.c) ?[*:0]const u8 {
    runAssetCompiler(.{
        .args = .{ .vector = argv[0..len] },
        .environ = .{ .block = if (windows) .global else .{ .slice = std.mem.span(env.?) } },
    }) catch |err| return @errorName(err);
    return null;
}

fn runAssetCompiler(raw: std.process.Init.Minimal) !void {
    const heap = std.heap.page_allocator;
    var arena = std.heap.ArenaAllocator.init(heap);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: Io.Threaded = .init(heap, .{ .argv0 = .init(raw.args), .environ = raw.environ });
    defer threaded.deinit();
    var environ = try raw.environ.createMap(a);
    const io = threaded.io();
    var buffer: [65536]u8 = undefined;
    var file: Io.File.Writer = .init(.stdout(), io, &buffer);
    return assetCommand(.{
        .minimal = raw,
        .arena = &arena,
        .gpa = heap,
        .io = io,
        .environ_map = &environ,
        .preopens = try std.process.Preopens.init(a),
    }, try raw.args.toSlice(a), &file.interface);
}

fn assetCommand(init: std.process.Init, args: []const [:0]const u8, w: *Io.Writer) !void {
    const a = init.arena.allocator();
    const io = init.io;
    if (std.mem.eql(u8, args[1], "schema")) {
        if (args.len != 5) return error.InvalidArguments;
        try assets.schema(a, io, args[2], args[3], args[4], w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "models")) {
        if (args.len < 4) return error.InvalidArguments;
        try assets.inspect(a, io, args[2], args[3], args[4..], w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "scenes")) {
        if (args.len < 3 or args.len > 4) return error.InvalidArguments;
        try assets.scenes(a, io, args[2], if (args.len == 4) args[3] else null, w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "assemble")) {
        try assets.assemble(a, io, args[2..], w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "audit-models")) {
        return @import("model_audit.zig").audit(init, args[1..], w);
    }
    if (std.mem.eql(u8, args[1], "roster")) {
        if (args.len != 5) return error.InvalidArguments;
        try assets.roster(a, io, args[2..], w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "import-models")) {
        if (args.len < 5 or args.len > 6) return error.InvalidArguments;
        try assets.importModels(a, io, args[2..], w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "pack")) {
        if (args.len != 5) return error.InvalidArguments;
        const cwd = Io.Dir.cwd();
        const start = Io.Clock.awake.now(io);
        const snapshot = try cwd.readFileAlloc(io, args[2], a, .limited(128 * 1024 * 1024));
        const models = try cwd.readFileAlloc(io, args[3], a, .limited(128 * 1024 * 1024));
        const out = try @import("ingest.zig").pack(snapshot, models);
        defer std.heap.page_allocator.free(out);
        try assets.save(io, args[4], out);
        const elapsed = Io.Clock.awake.now(io).nanoseconds - start.nanoseconds;
        try line(w, .{ .file = args[4], .bytes = out.len, .seconds = @as(f64, @floatFromInt(elapsed)) / 1e9 });
        return w.flush();
    }
    return error.UnknownMode;
}
