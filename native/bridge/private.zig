//! One private host, reset only after matching its capture. Alternate two
//! response arenas so a previous state can supply arguments to the next call.
const std = @import("std");
const common = @import("common.zig");
const Channel = @import("channel.zig").Channel;
const src = @import("../assets/source.zig");
const frames = @import("private_frames.zig");
const commands = @import("commands.zig");
const Context = common.Context;
const Node = common.Node;
const Text = common.Text;
const out = common.out;
const Arena = std.heap.ArenaAllocator;

pub const Session = struct {
    c: Context,
    channel: *Channel,
    snapshot: Node,
    meta: Node,
    state: Node = .{},
    active: bool = false,
    profile: bool = false,
    seed: ?i32 = null,
    probe: ?@import("../core/probe.zig").Probe = null,
    batch: u32 = 1024,
    page_size: u32 = 128,
    record_limit: u32 = frames.default_limit,
    current: u1 = 0,
    buffers: [2]Arena = .{ .init(std.heap.page_allocator), .init(std.heap.page_allocator) },

    pub fn init(c: Context, ch: *Channel, snapshot: Node) !Session {
        const host = ch.host;
        const meta = try snapshot.need("meta");
        if (try snapshot.read(u32, "schema") != 1 or !meta.get("backend").is("bloons-agent")) return error.ExpectedSoloCapture;
        if (!meta.get("patch").is(src.build) or !host.get("version").is(src.version)) return error.UnsupportedBuild;
        const layout = try snapshot.need("geometry");
        if (!snapshot.get("geometryHash").is(try common.digest(c.a, layout)) or !layout.get("map").is(try meta.str("map"))) return error.MismatchedGeometry;
        for ([_]Text{ "map", "mode", "hero" }) |key| {
            if (!host.has(key) or !meta.has(key)) return error.MissingIdentity;
            try common.check(key, host.get(key), meta.get(key));
        }
        if (host.get("expected").has("difficulty")) try common.check("difficulty", host.get("expected").get("difficulty"), meta.get("difficulty"));
        var m = try out.copy(c.a, meta);
        if (host.get("rulesMap").exists()) try out.put(c.a, &m, "rulesMap", try host.str("rulesMap"));
        try out.extend(c.a, &m, .{ .backend = "popcount-headless-v1", .captureHash = try common.digest(c.a, snapshot), .seed = try host.read(i32, "seed"), .session = try host.str("session"), .doubleCash = try host.read(bool, "doubleCash") });
        return .{ .c = c, .channel = ch, .snapshot = snapshot, .meta = m };
    }
    pub fn deinit(self: *Session) void {
        for (&self.buffers) |*arena| arena.deinit();
    }
    pub fn release(self: *Session) !void {
        if (!self.active or self.channel.pending) return;
        self.active = false;
        const reply = try self.channel.call(self.c, .{ .op = "release" });
        if (!try reply.read(bool, "released")) return error.ReleaseFailed;
    }
    fn replace(self: *Session, fields: anytype) !void {
        var temp = self.c;
        const next = self.current ^ 1;
        _ = self.buffers[next].reset(.retain_capacity);
        temp.a = self.buffers[next].allocator();
        self.state = try self.channel.call(temp, fields);
        self.current = next;
    }

    pub fn refresh(self: *Session) !void {
        try self.replace(.{ .op = "state" });
    }
    pub fn tick(self: *const Session) !u32 {
        return self.state.read(u32, "tick");
    }
    pub fn round(self: *const Session) !u32 {
        return self.state.read(u32, "round");
    }
    pub fn running(self: *const Session) !bool {
        return self.state.read(bool, "active");
    }
    pub fn playing(self: *const Session) bool {
        return self.state.get("phase").is("playing");
    }

    pub fn boundary(self: *const Session) !Node {
        var result = try common.summary(self.c.a, self.state);
        if (self.state.has("cashSpent")) try out.put(self.c.a, &result, "cashSpent", self.state.get("cashSpent"));
        if (self.state.get("abilities").nonempty()) try out.put(self.c.a, &result, "abilities", self.state.get("abilities"));
        try out.put(self.c.a, &result, "stateHash", try common.digest(self.c.a, self.state));
        return self.c.clone(result);
    }

    pub fn reset(self: *Session) !Node {
        if (self.probe) |probe| {
            try self.replace(.{ .op = "reset", .profile = self.profile, .seed = try self.meta.read(i32, "seed"), .probe = probe });
        } else if (self.seed) |seed| {
            try self.replace(.{ .op = "reset", .profile = self.profile, .seed = seed });
        } else try self.replace(.{ .op = "reset", .profile = self.profile });
        self.active = true;
        const s = self.state;
        if (!self.playing() or try self.running()) return error.PrivateHostNotIdle;
        try common.check("difficulty", s.get("difficulty"), self.meta.get("difficulty"));
        var initial = try out.copy(self.c.a, try self.snapshot.need("state"));
        if (self.probe) |p| {
            try out.extend(self.c.a, &initial, .{ .round = p.first, .startRound = p.first, .endRound = p.last, .availableCash = p.cash, .lives = p.lives });
        }
        for ([_]Text{ "player", "round", "startRound", "endRound", "lives", "shield", "availableCash", "towers", "abilities" }) |key| {
            const original = try initial.need(key);
            try common.check(key, s.get(key), original);
        }
        const shop = try self.channel.call(self.c, .{ .op = "shop" });
        try common.check("shop", shop, try self.snapshot.need("shop"));
        // A displaced start has no corresponding preview in the idle capture.
        const rounds: []const Node = if (self.probe != null) &.{} else try self.snapshot.items("rounds");
        if (rounds.len > 1000) return error.InvalidPreview;
        var i: usize = 0;
        while (i < rounds.len) : (i += 20) {
            const limit = @min(20, rounds.len - i);
            const page = try self.channel.call(self.c, .{ .op = "rounds", .start = try self.round() + i, .count = limit });
            try common.check("rounds", page, try out.node(self.c.a, rounds[i .. i + limit]));
        }
        const count = try self.verifyGrids();
        return out.node(self.c.a, .{ .map = try self.meta.str("map"), .version = src.version, .shop = (try shop.list()).len, .placements = count, .previews = rounds.len, .initialHash = try common.digest(self.c.a, s) });
    }

    fn verifyGrids(self: *Session) !usize {
        const grids = self.snapshot.get("placements");
        if (!grids.exists()) return 0;
        const a = self.c.a;
        var sets = out.object();
        var count: usize = 0;
        for (try grids.keys()) |key| {
            const rows = try grids.items(key);
            if (rows.len == 0) continue;
            if (rows.len > 256) return error.InvalidGrid;
            var points = out.array(a);
            var valid = out.array(a);
            for (rows) |p| {
                try commands.point(p);
                try out.add(a, &points, try common.subset(a, p, &.{ "x", "y" }));
                try out.add(a, &valid, try p.read(bool, "valid"));
            }
            const hash = try common.digest(a, points);
            if (!sets.has(hash)) try out.put(a, &sets, hash, .{ .points = points, .expected = out.object() });
            const set = try out.field(&sets, hash);
            try out.put(a, try out.field(set, "expected"), key, valid);
            count += rows.len;
        }
        for (try sets.keys()) |hash| {
            const group = sets.get(hash);
            const expected = group.get("expected");
            const names = try expected.keys();
            if (names.len > 64) return error.TooManyTowers;
            const masks = try self.channel.call(self.c, .{ .op = "sites", .towers = names, .points = group.get("points") });
            try common.check("placements", masks, expected);
        }
        return count;
    }

    pub fn apply(self: *Session, action: Node) !void {
        if (!self.playing()) return error.MatchEnded;
        try self.replace(.{ .op = "act", .action = action });
    }
    pub fn advance(self: *Session, ticks: u32, until_idle: bool) !void {
        if (ticks > frames.round_ceiling) return error.AdvanceTooLarge;
        var remaining = ticks;
        while (remaining != 0 and self.playing()) {
            if (until_idle and !try self.running()) break;
            const count = @min(4096, remaining);
            const before = try self.tick();
            try self.replace(.{ .op = "advance", .ticks = count, .untilIdle = until_idle, .compact = remaining > count });
            const elapsed = try self.tick() -| before;
            if (elapsed == 0 or elapsed > count) return error.ClockFailure;
            remaining -= elapsed;
        }
        if (!self.state.get("towers").exists()) try self.refresh();
    }
    pub fn sync(self: *Session, to: u32) !void {
        const before = try self.tick();
        if (to < before) return error.ReversedClock;
        try self.advance(to - before, false);
        if (try self.tick() != to) return error.ClockFailure;
    }

    /// Drain only to the next decision or round end. Short pages are legal.
    /// Refresh once at the gate so readiness and purchases see a full state.
    pub fn traceTicks(self: *Session, trace: *frames.Round, ticks: u32) !void {
        var remaining = ticks;
        while (remaining != 0 and !trace.ended) {
            const count = try trace.requestSize(remaining);
            const before = trace.tick;
            try self.replace(.{ .op = "trace", .ticks = count });
            try trace.page(self.buffers[self.current].allocator(), self.state, count);
            if (!trace.ended and trace.tick - trace.origin == frames.round_ceiling) return error.RoundTickCeiling;
            if (!trace.ended and trace.stream.remaining == 0) return error.RecordingBudgetExhausted;
            remaining -= trace.tick - before;
        }
        try self.refresh();
        if (try self.running() == trace.ended or try self.tick() != trace.tick) return error.ClockFailure;
        if (!trace.ended and (try self.round() != trace.number or try self.state.read(u32, "frame") != trace.tick - trace.origin))
            return error.ClockFailure;
    }

    // Unrecorded runs have no final frame. Query the factory once, only
    // on exhaustion, without replacing the last known state or error.
    pub fn reportCeiling(self: *Session) void {
        const number = self.round() catch return;
        const last = self.tick() catch return;
        const samples = self.channel.call(self.c, .{ .op = "bloons" }) catch |err| {
            std.log.err("RoundTickCeiling: round {d}, last tick {d}, bloons unavailable ({s})", .{ number, last, @errorName(err) });
            return;
        };
        const survivors = frames.Survivors.measure(samples.list() catch return) catch return;
        survivors.report(error.RoundTickCeiling, number, last);
    }

    pub fn step(self: *Session, action: Node) !void {
        if (try self.running() or !self.playing()) return error.NotIdle;
        const start = try self.tick();
        try self.replace(.{ .op = "act", .action = action, .ticks = self.batch });
        if (try self.tick() < start or try self.tick() - start > self.batch) return error.ClockFailure;
        while (try self.running()) {
            const before = try self.tick();
            if (before - start >= frames.round_ceiling) {
                self.reportCeiling();
                return error.RoundTickCeiling;
            }
            const count = @min(self.batch, frames.round_ceiling - (before - start));
            try self.replace(.{ .op = "advance", .ticks = count, .untilIdle = true, .compact = true });
            const elapsed = try self.tick() -| before;
            if (elapsed == 0 or elapsed > count) return error.ClockFailure;
        }
        if (!self.state.get("towers").exists()) try self.refresh();
    }
};
