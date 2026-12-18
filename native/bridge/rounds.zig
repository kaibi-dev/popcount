//! Bind logical placement ordinals to the IDs produced by this private
//! simulation. No live dispatch. A reset gets a fresh mapping.
const std = @import("std");
const common = @import("common.zig");
const out = common.out;
const Node = common.Node;
const commands = @import("commands.zig");
const Session = @import("private.zig").Session;
const frames = @import("private_frames.zig");

const Timed = commands.Timed;
const Status = enum { submitted, match_ended, missed_round, armed, budget, timeout };

fn bloonBases(s: *Session, steps: []const Timed) !Node {
    const c = s.c;
    var bases = out.object();
    for (steps) |step| if (step.bloon != null) {
        const models = try c.json(s.channel.dir, "models.json", 256 * 1024 * 1024);
        if (!common.equal(s.channel.host.get("map"), models.get("map")) or !common.equal(models.get("version"), s.channel.host.get("version"))) return error.UnrelatedModels;
        for (try models.items("layers")) |row| try out.put(c.a, &bases, try row.str("name"), try row.str("baseId"));
        break;
    };
    return bases;
}

// Keep one round cursor across actions. A trace request never crosses the
// next gate, even when the host returns fewer ticks than requested.
const Driver = struct {
    s: *Session,
    stream: ?*frames.Stream,
    trace: ?frames.Round = null,
    origin: u32 = 0,
    last: u32 = 0,
    bases: Node = .{},

    fn submit(d: *Driver, action: Node) !void {
        const s = d.s;
        const number = try s.round();
        const start = action.get("op").is("start");
        const active = try s.running();
        if (start and active) return error.NotIdle;
        d.last = try s.tick();
        try s.apply(action);
        if (try s.tick() != d.last) return error.ClockFailure;
        if (try s.running() != (start or active) or try s.round() != number) return error.UnexpectedRound;
        if (start) {
            d.origin = d.last;
            if (d.stream) |stream| d.trace = try stream.start(number, d.origin);
        }
    }

    fn advance(d: *Driver, ticks: u32) !void {
        const s = d.s;
        if (!try s.running()) return s.advance(ticks, false);
        if (d.trace) |*trace| {
            s.traceTicks(trace, ticks) catch |err| {
                if (err == error.RecordingBudgetExhausted or err == error.RoundTickCeiling) {
                    trace.survivors.report(err, trace.number, trace.tick);
                } else std.log.err("{s}: private round {d} after tick {d}", .{ @errorName(err), trace.number, trace.tick });
                return err;
            };
        } else {
            const remaining = frames.round_ceiling -| (try s.tick() - d.origin);
            try s.advance(@min(ticks, remaining), true);
            if (try s.running() and try s.tick() - d.origin == frames.round_ceiling) {
                s.reportCeiling();
                return error.RoundTickCeiling;
            }
        }
    }

    fn drain(d: *Driver) !void {
        if (try d.s.running()) try d.advance(frames.round_ceiling);
    }

    fn waitFor(d: *Driver, step: Timed, micro_origin: ?u32, purchases: ?*const Purchases) !Status {
        const s = d.s;
        var eligible: ?u32 = null;
        while (true) {
            if (!s.playing()) return .match_ended;
            const round = try s.round();
            const tick = try s.tick();
            const running = try s.running();
            if (step.round > 0 and round > step.round) return .missed_round;
            var wait = d.last +| step.delay -| tick;
            if (round < step.round or (step.frame != 0 and !running)) {
                if (!running) return .armed;
                wait = 4096;
            } else if (step.frame != 0) wait = @max(wait, step.frame -| try s.state.read(u32, "frame"));
            // Micro plans retain the companion's one-command-per-tick rule.
            if (micro_origin != null and running and tick == d.last) wait = @max(wait, 1);
            if (wait == 0) {
                if (eligible == null) eligible = tick;
                if (tick - eligible.? > step.timeout) return .timeout;
                const ready = try step.ready(s.state, d.bases) and
                    (if (purchases) |p| try p.abilityReady(s.state, step) else true);
                if (ready) return .submitted;
                wait = 1;
            }
            // Recorded runs use the stream budget across rounds.
            if (micro_origin != null and d.stream == null) {
                const remaining = 1_000_000 -| (tick - micro_origin.?);
                if (remaining == 0) return .budget;
                wait = @min(wait, remaining);
            }
            try d.advance(wait);
        }
    }
};

fn micro(d: *Driver, plan: commands.Plan) !Node {
    const s = d.s;
    const c = s.c;
    d.bases = try bloonBases(s, plan.steps);
    const origin = try s.tick();
    d.last = origin;
    var submitted = out.array(c.a);
    const status: Status = for (plan.steps) |step| {
        const gate = try d.waitFor(step, origin, null);
        if (gate != .submitted) break gate;
        try out.add(c.a, &submitted, .{ .action = step.action, .tick = try s.tick(), .round = try s.round(), .frame = try s.state.read(u32, "frame") });
        try d.submit(step.action);
    } else .submitted;
    // Only complete rounds are admissible as strict evidence.
    if (d.stream != null) try d.drain();
    return out.node(c.a, .{ .schema = 1, .meta = s.meta, .status = status, .index = (try submitted.list()).len, .total = plan.steps.len, .tick = try s.tick(), .elapsed = try s.tick() - origin, .steps = plan.commands, .submitted = submitted, .after = try c.clone(s.state) });
}

pub fn bindPlacements(a: common.Allocator, step: Timed, ids: []const ?u32) !Node {
    var action = try out.copy(a, step.action);
    for (try step.placementFields()) |field| {
        const ordinal = try action.read(u32, field);
        if (ordinal == 0 or ordinal > ids.len) return error.UnknownPlacement;
        try out.put(a, &action, field, ids[ordinal - 1] orelse return error.SoldTower);
    }
    return action;
}

const Purchases = struct {
    ids: std.ArrayList(?u32) = .empty,

    fn findAbility(self: *const Purchases, state: Node, step: Timed) !Node {
        const ordinal = try step.action.read(u32, "tower");
        const tower_id = self.ids.items[ordinal - 1] orelse return error.SoldTower;
        const expected = if (step.action.has("name")) try step.action.str("name") else null;
        var match: ?Node = null;
        for (try state.items("abilities")) |row| {
            if (try row.read(u32, "tower") != tower_id) continue;
            if (expected) |wanted| if (!row.get("name").is(wanted)) continue;
            if (match != null) return error.AmbiguousAbility;
            match = row;
        }
        return match orelse return error.UnknownAbility;
    }

    fn abilityReady(self: *const Purchases, state: Node, step: Timed) !bool {
        if (!step.wait_ready or !try step.abilityTowerField()) return true;
        const row = try self.findAbility(state, step);
        return row.read(bool, "usable");
    }

    fn submit(self: *Purchases, d: *Driver, step: Timed) !Node {
        const s = d.s;
        const a = s.c.a;
        var action = try bindPlacements(a, step, self.ids.items);
        if (try step.abilityTowerField()) {
            const row = try self.findAbility(s.state, step);
            out.remove(&action, "tower");
            out.remove(&action, "name");
            try out.put(a, &action, "id", try row.read(u32, "id"));
        }
        // A spawned child or temporary tower may already be on the map.
        // Compare the two adjacent responses while both arenas are valid.
        const before = s.state.get("towers");
        try d.submit(action);
        if (action.get("op").is("place")) {
            var result: ?u32 = null;
            for (try s.state.items("towers")) |tower| {
                if (!tower.get("tower").is(try action.str("tower"))) continue;
                const id = try tower.read(u32, "id");
                if (try common.id(before, id) != null) continue;
                if (result != null) return error.UnexpectedPurchase;
                result = id;
            }
            try self.ids.append(a, result orelse return error.MissingPurchase);
        } else if (action.get("op").is("sell") or action.get("op").is("upgrade") or action.get("op").is("paragon")) {
            // A sacrifice can remove several placements at once. Keep their
            // ordinal slots retired even if a later purchase reuses a raw ID.
            for (self.ids.items) |*slot| {
                const id = slot.* orelse continue;
                if (try common.id(s.state.get("towers"), id) == null) slot.* = null;
            }
        }
        return action;
    }
};

pub const Input = union(enum) { program: Node, micro: commands.Plan };

pub fn run(s: *Session, input: Input, capture: ?*frames.Capture) !Node {
    const dest = capture orelse return play(s, input, null);
    var buffer: [65536]u8 = undefined;
    var hashing: [16384]u8 = undefined;
    var file = dest.file.file.writerStreaming(s.c.io, &buffer);
    var discard = std.Io.Writer.Discarding.init(&buffer);
    const sink = if (dest.digest == null) &file.interface else &discard.writer;
    var hashed = sink.hashed(std.crypto.hash.sha2.Sha256.init(.{}), &hashing);
    var stream = frames.Stream{ .writer = &hashed.writer, .page_size = s.page_size, .remaining = s.record_limit };
    const result = try play(s, input, &stream);
    try hashed.writer.flush();
    try sink.flush();
    try dest.finish(stream.totals, hashed.hasher.finalResult());
    return result;
}

fn play(s: *Session, input: Input, stream: ?*frames.Stream) !Node {
    const a = s.c.a;
    var d = Driver{ .s = s, .stream = stream };
    if (input == .micro) return micro(&d, input.micro);
    if ((try s.state.items("towers")).len != 0) return error.ExpectedEmptyMap;
    const orders = try commands.program(a, input.program, try s.round(), try s.state.read(u32, "endRound"));
    d.bases = try bloonBases(s, orders);
    var purchases = Purchases{};
    var trace = try out.node(a, .{ .schema = 1, .meta = s.meta, .initial = try s.boundary(), .steps = out.array(a) });
    var i: usize = 0;
    while (i < orders.len and s.playing()) {
        const step = orders[i];
        i += 1;
        errdefer std.log.err("Private decision {d} on round {d}", .{ i, step.round });
        if (try s.round() != step.round) return error.UnexpectedRound;
        if (!step.action.get("op").is("start")) {
            const action = try purchases.submit(&d, step);
            try out.append(a, &trace, "steps", .{ .action = action, .after = try s.boundary() });
            continue;
        }
        var row = try out.node(a, .{ .action = step.action });
        if (stream == null and (i == orders.len or orders[i].round != step.round)) {
            try s.step(step.action);
        } else {
            try d.submit(step.action);
            while (i < orders.len and orders[i].round == step.round) : (i += 1) {
                switch (try d.waitFor(orders[i], null, &purchases)) {
                    .submitted => {},
                    .match_ended => break,
                    .timeout => return error.GateTimeout,
                    else => return error.MissedRound,
                }
                const frame = try s.state.read(u32, "frame");
                const action = try purchases.submit(&d, orders[i]);
                try out.append(a, &row, "during", .{ .tick = d.last, .frame = frame, .action = action, .after = try s.boundary() });
            }
            try d.drain();
        }
        try out.put(a, &row, "after", try s.boundary());
        try out.append(a, &trace, "steps", row);
    }
    return trace;
}

pub fn replayStep(s: *Session, action: Node, row: Node) !void {
    if (!row.has("during")) return s.step(action);
    if (!action.get("op").is("start")) return error.InvalidTrace;
    var d = Driver{ .s = s, .stream = null };
    try d.submit(action);
    for (try row.items("during")) |event| {
        const tick = try event.read(u32, "tick");
        if (tick < d.last or tick - d.origin > frames.round_ceiling) return error.ClockFailure;
        if (tick > d.last) try d.advance(tick - d.last);
        if (!try s.running() or try s.tick() != tick or try s.state.read(u32, "frame") != try event.read(u32, "frame")) return error.ClockFailure;
        try d.submit(try commands.immediate(s.c.a, event.get("action")));
        try common.check("during", try s.boundary(), event.get("after"));
    }
    try d.drain();
}
