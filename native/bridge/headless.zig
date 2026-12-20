//! Drive only the companion's explicitly armed private simulation. Each
//! experiment verifies its origin and can be repeated from a clean reset.
const std = @import("std");
const common = @import("common.zig");
const commands = @import("commands.zig");
const Session = @import("private.zig").Session;
const Channel = @import("channel.zig").Channel;
const frames = @import("private_frames.zig");
const Capture = frames.Capture;
const rounds = @import("rounds.zig");
const Context = common.Context;
const Node = common.Node;
const Text = common.Text;
const out = common.out;
const eq = common.eq;
const Mode = enum { check, actions, program, plan, micro, replay, compare };
pub const Options = struct {
    session: Text = "",
    snapshot: Text = "",
    output: ?Text = null,
    mode: Mode = .check,
    source: ?Text = null,
    frames: ?Text = null,
    changes: ?Text = null,
    verify: bool = false,
    profile: bool = false,
    seed: ?i32 = null,
    hero: ?Text = null,
    knowledge: ?Node = null,
    boss: ?@import("../boss/spec.zig").Family = null,
    elite: bool = false,
    probe: ?@import("../core/probe.zig").Probe = null,
    batch: u32 = 1024,
    page: u32 = 128,
    limit: u32 = frames.default_limit,
    pub fn parse(c: Context, args: []const Text) !Options {
        var v = Options{};
        var recording_options = false;
        var it = common.Args{ .list = args };
        while (it.next()) |key| {
            if (eq(key, "--profile")) {
                v.profile = true;
            } else if (eq(key, "--knowledge")) {
                if (v.knowledge != null) return error.RepeatedOption;
                v.knowledge = try parseKnowledge(c.a, try it.value());
            } else if (eq(key, "--hero")) {
                if (v.hero != null) return error.RepeatedOption;
                v.hero = try it.value();
            } else if (eq(key, "--boss")) {
                if (v.boss != null) return error.RepeatedOption;
                v.boss = try @import("../catalog/types/calendar.zig").resolve(try it.value());
            } else if (eq(key, "--elite")) {
                if (v.elite) return error.RepeatedOption;
                v.elite = true;
            } else if (eq(key, "--probe")) {
                if (v.probe != null) return error.RepeatedOption;
                v.probe = try @import("../core/probe.zig").Probe.parse(try c.file(try it.value()));
            } else if (eq(key, "--seed")) {
                if (v.seed != null) return error.RepeatedOption;
                v.seed = try std.fmt.parseInt(i32, try it.value(), 10);
            } else if (eq(key, "--batch")) {
                v.batch = try std.fmt.parseInt(u32, try it.value(), 10);
                if (v.batch == 0 or v.batch > 4096) return error.InvalidBatch;
            } else if (eq(key, "--page")) {
                recording_options = true;
                v.page = try std.fmt.parseInt(u32, try it.value(), 10);
                if (v.page == 0 or v.page > 1024) return error.InvalidPage;
            } else if (eq(key, "--record-limit")) {
                recording_options = true;
                v.limit = try std.fmt.parseInt(u32, try it.value(), 10);
                if (v.limit == 0) return error.InvalidRecordLimit;
            } else if (eq(key, "--frames")) {
                if (v.frames != null) return error.RepeatedOption;
                v.frames = try it.value();
            } else if (eq(key, "--session")) v.session = try it.value() else if (eq(key, "--snapshot")) v.snapshot = try it.value() else if (eq(key, "--out")) v.output = try it.value() else if (eq(key, "--verify")) v.verify = true else if (eq(key, "--changes")) v.changes = try it.value() else {
                if (v.mode != .check or !std.mem.startsWith(u8, key, "--")) return error.InvalidArguments;
                v.mode = std.meta.stringToEnum(Mode, key[2..]) orelse return error.InvalidArguments;
                if (v.mode == .check) return error.InvalidArguments;
                if (v.mode != .plan) v.source = try it.value();
            }
        }
        const recordable = v.mode == .program or v.mode == .micro;
        if (v.elite and v.boss == null) return error.MissingBoss;
        if ((v.profile or v.probe != null) and !recordable) return error.InvalidEvidenceOptions;
        if (v.batch != 1024 and v.mode != .program) return error.InvalidEvidenceOptions;
        if (recording_options and (!recordable or v.frames == null)) return error.InvalidEvidenceOptions;
        if (v.session.len == 0 or v.snapshot.len == 0) return error.ExpectedSessionAndSnapshot;
        if (v.changes != null and v.mode != .compare) return error.InvalidEvidenceOptions;
        switch (v.mode) {
            .compare => if (v.frames == null) return error.InvalidEvidenceOptions,
            .program, .micro => if (v.frames) |path| {
                if (v.output) |trace| {
                    const dest = try std.fs.path.resolveAlloc(c.a, &.{try c.absolute(path)});
                    const other = try std.fs.path.resolveAlloc(c.a, &.{try c.absolute(trace)});
                    if (std.ascii.eqlIgnoreCase(dest, other)) return error.DuplicateOutput;
                }
                try c.checkNew(path);
            },
            else => if (v.frames != null) return error.InvalidEvidenceOptions,
        }
        if (v.output) |path| try c.checkNew(path);
        return v;
    }
};

fn parseKnowledge(a: common.Allocator, value: Text) !Node {
    if (eq(value, "all") or eq(value, "none")) return out.node(a, value);
    var ids = out.array(a);
    var it = std.mem.splitScalar(u8, value, ',');
    while (it.next()) |raw| {
        const id = @import("../assets/source.zig").trim(raw);
        if (id.len == 0 or eq(id, "all") or eq(id, "none")) return error.InvalidKnowledge;
        if (try ids.hasString(id)) return error.DuplicateKnowledge;
        try out.add(a, &ids, id);
    }
    return ids;
}

fn execute(s: *Session, v: Options, src: Node, initial: Node, capture: ?*Capture) !Node {
    const c = s.c;
    switch (v.mode) {
        .check => return initial,
        .program => return rounds.run(s, .{ .program = src }, capture),
        .micro => return rounds.run(s, .{ .micro = try commands.Plan.parse(c.a, src, try s.round()) }, capture),
        .compare => return @import("private_evidence.zig").compare(s, src, v.frames.?, v.changes),
        .replay => {
            if (try src.read(u32, "schema") != 1) return error.InvalidTrace;
            try common.check("metadata", s.meta, src.get("meta"));
            try common.check("initial", try s.boundary(), src.get("initial"));
            const rows = try src.items("steps");
            if (rows.len > 10_000) return error.InvalidActionCount;
            var actions = out.array(c.a);
            for (rows) |r| try out.add(c.a, &actions, try commands.immediate(c.a, r.get("action")));
            for (rows, try actions.list(), 0..) |r, action, i| {
                errdefer std.log.err("Private replay diverged at decision {d}", .{i + 1});
                try rounds.replayStep(s, action, r);
                try common.check("after", try s.boundary(), r.get("after"));
            }
            return src;
        },
        .actions, .plan => {
            const actions = if (v.mode == .actions) try commands.sequence(c.a, src, false) else null;
            var trace = try out.node(c.a, .{ .schema = 1, .meta = s.meta, .initial = try s.boundary(), .steps = out.array(c.a) });
            for (0..if (actions) |rows| rows.len else 512) |i| {
                errdefer std.log.err("Private decision {d} failed", .{i + 1});
                const action = if (actions) |rows| rows[i] else try @import("pilot.zig").choose(s);
                try s.step(action);
                try out.append(c.a, &trace, "steps", .{ .action = action, .after = try s.boundary() });
                if (actions == null and !s.playing()) return trace;
            }
            if (actions == null) return error.DecisionLimit;
            return trace;
        },
    }
}

pub fn run(c: Context, args: []const Text) !void {
    const v = try Options.parse(c, args);
    const snapshot = try c.file(v.snapshot);
    const source = if (v.source) |path| try c.file(path) else Node{};
    var staged = if (v.mode != .compare and v.frames != null) try Capture.open(c, v.frames.?) else null;
    const capture = if (staged) |*file| file else null;
    defer if (capture) |dest| dest.file.deinit(c.io);
    var channel = try Channel.open(c, v.session);
    defer channel.dir.close(c.io);
    var s = try Session.init(c, &channel, snapshot, v.hero);
    defer s.deinit();
    if (v.knowledge) |knowledge| {
        if ((channel.host.read(u32, "knowledgeVersion") catch 0) != 1) return error.UnsupportedKnowledgeOverride;
        s.knowledge = knowledge;
    }
    if (v.probe) |probe| {
        if ((channel.host.read(u32, "probeVersion") catch 0) != 1) return error.UnsupportedProbe;
        s.probe = probe;
        try out.put(c.a, &s.meta, "probe", probe);
    }
    if (v.seed) |seed| {
        if ((channel.host.read(u32, "seedVersion") catch 0) != 1) return error.UnsupportedSeedOverride;
        s.seed = seed;
        try out.put(c.a, &s.meta, "seed", seed);
    }
    if (v.boss) |boss| try s.setBoss(boss, v.elite);
    if (v.profile and (channel.host.read(u32, "profileVersion") catch 0) != 1) return error.UnsupportedProfiler;
    if (v.page > (channel.host.read(u32, "maxPage") catch 256)) return error.UnsupportedPageSize;
    s.profile = v.profile;
    s.batch = v.batch;
    s.page_size = v.page;
    s.record_limit = v.limit;
    errdefer s.release() catch |err| std.log.err("Private release failed: {s}", .{@errorName(err)});
    const initial = try s.reset();
    const result = try execute(&s, v, source, initial, capture);
    const final = try c.clone(s.state);
    var report = try common.subset(c.a, final, &.{ "tick", "round", "lives", "phase" });
    try out.extend(c.a, &report, .{ .initial = initial, .resultHash = try common.digest(c.a, result), .cash = final.get("availableCash") });
    if (final.has("cashSpent")) try out.put(c.a, &report, "cashSpent", final.get("cashSpent"));
    switch (v.mode) {
        .check => {},
        .compare => try out.put(c.a, &report, "comparison", result),
        .micro => try out.extend(c.a, &report, .{ .status = result.get("status"), .submitted = result.get("index") }),
        else => try out.put(c.a, &report, "decisions", (try result.items("steps")).len),
    }
    if (v.profile) try out.put(c.a, &report, "profile", try channel.call(c, .{ .op = "metrics" }));
    if (v.verify) {
        try common.check("reset", try s.reset(), initial);
        try common.check("repeat", try execute(&s, v, source, initial, capture), result);
        try common.check("final", s.state, final);
        if (v.profile) {
            const repeat = try channel.call(c, .{ .op = "metrics" });
            try common.check("rng", try report.get("profile").need("rng"), try repeat.need("rng"));
            try out.put(c.a, &report, "repeatProfile", repeat);
        }
        try out.put(c.a, &report, "repeatVerified", true);
    }
    if (capture) |dest| try out.put(c.a, &report, "frames", try dest.report(c, v.frames.?));
    try s.release();
    if (v.output) |path| try c.save(path, result);
    if (capture) |dest| try dest.file.link(c.io);
    try c.line(report);
}
