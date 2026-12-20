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
const calendar = @import("../catalog/types/calendar.zig");

pub const Session = struct {
    c: Context,
    channel: *Channel,
    snapshot: Node,
    meta: Node,
    state: Node = .{},
    active: bool = false,
    profile: bool = false,
    seed: ?i32 = null,
    hero: ?Text = null,
    knowledge: ?Node = null,
    probe: ?@import("../core/probe.zig").Probe = null,
    batch: u32 = 1024,
    page_size: u32 = 128,
    record_limit: u32 = frames.default_limit,
    current: u1 = 0,
    buffers: [2]Arena = .{ .init(std.heap.page_allocator), .init(std.heap.page_allocator) },

    pub fn init(c: Context, ch: *Channel, snapshot: Node, hero: ?Text) !Session {
        const host = ch.host;
        const meta = try snapshot.need("meta");
        if (try snapshot.read(u32, "schema") != 1 or !meta.get("backend").is("bloons-agent")) return error.ExpectedSoloCapture;
        if (!meta.get("patch").is(src.build) or !host.get("version").is(src.version)) return error.UnsupportedBuild;
        const layout = try snapshot.need("geometry");
        if (!snapshot.get("geometryHash").is(try common.digest(c.a, layout)) or !layout.get("map").is(try meta.str("map"))) return error.MismatchedGeometry;
        for ([_]Text{ "map", "mode", "hero" }) |key| {
            if (!host.has(key) or !meta.has(key)) return error.MissingIdentity;
            if (hero != null and common.eq(key, "hero")) continue;
            try common.check(key, host.get(key), meta.get(key));
        }
        if (host.get("expected").has("difficulty")) try common.check("difficulty", host.get("expected").get("difficulty"), meta.get("difficulty"));
        var m = try out.copy(c.a, meta);
        if (m.has("boss")) return error.ExpectedSoloCapture;
        if (hero) |name| {
            if ((host.read(u32, "heroVersion") catch 0) != 1) return error.UnsupportedHeroOverride;
            try out.put(c.a, &m, "hero", name);
        }
        if (host.get("rulesMap").exists()) try out.put(c.a, &m, "rulesMap", try host.str("rulesMap"));
        try out.extend(c.a, &m, .{ .backend = "popcount-headless-v1", .captureHash = try common.digest(c.a, snapshot), .seed = try host.read(i32, "seed"), .session = try host.str("session"), .doubleCash = try host.read(bool, "doubleCash") });
        return .{ .c = c, .channel = ch, .snapshot = snapshot, .meta = m, .hero = hero };
    }

    pub fn setBoss(self: *Session, family: @import("../boss/spec.zig").Family, elite: bool) !void {
        if ((self.channel.host.read(u32, "bossVersion") catch 0) != 1) return error.UnsupportedBossOverride;
        if (self.meta.get("mode").is("Apopalypse")) return error.OverlappingBossMode;
        const first = if (self.probe) |p| p.first else try self.snapshot.get("state").read(u32, "startRound");
        const last = if (self.probe) |p| p.last else calendar.last;
        const event = try @import("../boss/compile_calendar.zig").plan(self.c.a, family, elite, first, last);
        try out.put(self.c.a, &self.meta, "boss", event.metadata);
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
        if (self.knowledge != null) try out.put(self.c.a, &result, "knowledge", try self.meta.need("knowledge"));
        if (self.state.has("cashSpent")) try out.put(self.c.a, &result, "cashSpent", self.state.get("cashSpent"));
        if (self.state.get("abilities").nonempty()) try out.put(self.c.a, &result, "abilities", self.state.get("abilities"));
        try out.put(self.c.a, &result, "stateHash", try common.digest(self.c.a, self.state));
        return self.c.clone(result);
    }

    pub fn resetRequest(self: *const Session) !Node {
        const a = self.c.a;
        var request = try out.node(a, .{ .op = "reset", .profile = self.profile });
        if (self.probe != null or self.seed != null) try out.put(a, &request, "seed", try self.meta.read(i32, "seed"));
        if (self.probe) |probe| try out.put(a, &request, "probe", probe);
        if (self.hero) |hero| try out.put(a, &request, "hero", hero);
        if (self.knowledge) |knowledge| try out.put(a, &request, "knowledge", knowledge);
        const boss = self.meta.get("boss");
        if (boss.exists()) try out.extend(a, &request, .{ .boss = try boss.str("family"), .elite = try boss.read(bool, "elite") });
        return request;
    }

    fn verifyStock(self: *const Session, actual: Node, captured: Node) !void {
        if (self.knowledge == null) return common.check("shop", actual, captured);
        // Knowledge can grant free purchases, change prices and extend range.
        // Keep the captured roster, unlocks, terrain and stock limits pinned.
        var expected = try out.copy(self.c.a, captured);
        for ([_]Text{ "price", "free", "range" }) |key| {
            if (!captured.has(key)) continue;
            if (try actual.read(f64, key) < 0) return error.InvalidStock;
            try out.put(self.c.a, &expected, key, actual.get(key));
        }
        try common.check("shop", actual, expected);
    }

    pub fn verifyShop(self: *const Session, shop: Node) !void {
        const original = try self.snapshot.need("shop");
        if (self.hero == null and self.knowledge == null) return common.check("shop", shop, original);
        const hero = try self.meta.str("hero");
        const rows = try shop.list();
        const expected = try original.list();
        if (rows.len != expected.len) return error.ShopSizeMismatch;
        var found = false;
        for (rows, expected) |actual, captured| {
            if (!try captured.flag("hero")) {
                try self.verifyStock(actual, captured);
                continue;
            }
            if (found or !captured.get("tower").is(try self.snapshot.get("meta").str("hero")) or
                !try actual.flag("hero") or !actual.get("tower").is(hero) or !try actual.flag("available")) return error.InvalidHeroShop;
            if (captured.get("tower").is(hero)) try self.verifyStock(actual, captured);
            found = true;
        }
        if (!found) return error.InvalidHeroShop;
    }

    pub fn resolveKnowledge(self: *Session, active: Node) !void {
        const requested = self.knowledge orelse return error.UnexpectedKnowledge;
        const ids = try active.list();
        if (requested.is("all")) {
            if (ids.len == 0) return error.MissingKnowledge;
        } else {
            const expected = if (requested.is("none")) 0 else (try requested.list()).len;
            if (ids.len != expected) return error.MismatchedKnowledge;
        }
        for (ids, 0..) |row, i| {
            const id = try row.string();
            if (id.len == 0 or (i > 0 and !std.mem.lessThan(u8, try ids[i - 1].string(), id))) return error.InvalidKnowledge;
            if (!requested.is("all") and !try requested.hasString(id)) return error.MismatchedKnowledge;
        }
        // The response arena is recycled on the next pair of calls.
        try out.put(self.c.a, &self.meta, "knowledge", try self.c.clone(active));
    }

    pub fn reset(self: *Session) !Node {
        try self.replace(try self.resetRequest());
        self.active = true;
        const s = self.state;
        if (!self.playing() or try self.running()) return error.PrivateHostNotIdle;
        for ([_]Text{ "map", "mode", "difficulty", "hero" }) |key| try common.check(key, s.get(key), self.meta.get(key));
        var initial = try out.copy(self.c.a, try self.snapshot.need("state"));
        if (self.knowledge != null) {
            try self.resolveKnowledge(try s.need("knowledge"));
            // The host independently matches these against CreateModded.
            // Explicit probe overrides below still take precedence.
            for ([_]Text{ "availableCash", "lives", "shield" }) |key| {
                if (try s.read(f64, key) < 0) return error.InvalidInitialState;
                try out.put(self.c.a, &initial, key, s.get(key));
            }
        }
        if (self.meta.has("boss")) try out.put(self.c.a, &initial, "endRound", calendar.last);
        if (self.probe) |p| {
            try out.extend(self.c.a, &initial, .{ .round = p.first, .startRound = p.first, .endRound = p.last, .availableCash = p.cash, .lives = p.lives });
        }
        for ([_]Text{ "player", "round", "startRound", "endRound", "lives", "shield", "availableCash", "towers", "abilities" }) |key| {
            const original = try initial.need(key);
            try common.check(key, s.get(key), original);
        }
        const shop = try self.channel.call(self.c, .{ .op = "shop" });
        try self.verifyShop(shop);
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
        var result = try out.node(self.c.a, .{ .map = try self.meta.str("map"), .version = src.version, .shop = (try shop.list()).len, .placements = count, .previews = rounds.len, .initialHash = try common.digest(self.c.a, s) });
        if (self.knowledge != null) try out.extend(self.c.a, &result, .{ .knowledge = self.meta.get("knowledge"), .shopHash = try common.digest(self.c.a, shop) });
        return result;
    }

    fn verifyGrids(self: *Session) !usize {
        const grids = self.snapshot.get("placements");
        if (!grids.exists()) return 0;
        const a = self.c.a;
        var sets = out.object();
        var count: usize = 0;
        for (try grids.keys()) |key| {
            // A replaced hero can have different terrain and footprint.
            if (self.hero != null and self.snapshot.get("meta").get("hero").is(key) and !self.meta.get("hero").is(key)) continue;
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
