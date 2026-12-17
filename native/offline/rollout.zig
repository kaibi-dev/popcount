//! Offline controller traces and sparse supervision. Labels require a successful
//! replay of every boundary against the same catalog before the first write.
const std = @import("std");
const sim = @import("../sim/match.zig");
const graph = @import("../catalog/catalog.zig");
const decisions = @import("../actions/decisions.zig");
const Decision = @import("../actions/command.zig").Decision;
const observe = @import("../replay/observe.zig");
const View = decisions.View;
const tactics = @import("tactical.zig");
const Config = @import("../actions/candidates.zig").Config;
const micro = @import("micro.zig");
const Node = @import("../ingest/json.zig").Node;
const model = @import("../catalog/model.zig");
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;
const limit = micro.max_steps;

pub fn line(w: *Writer, value: anytype) !void {
    try std.json.Stringify.value(value, .{ .emit_null_optional_fields = false }, w);
    try w.writeByte('\n');
}

pub const Result = struct {
    phase: sim.Phase,
    round: u32,
    tick: u32,
    lives: f64,
    shield: f64,
    cash: f64,
    towers: usize,
    draws: u64,
    fires: u64,
    shots: u32,
    bloons: u32,

    fn of(m: *const sim.Match) Result {
        return .{ .phase = m.phase, .round = m.number, .tick = m.tick, .lives = m.lives, .shield = m.shield, .cash = m.cash, .towers = m.towers.items.len, .draws = m.rng.draws, .fires = m.frames_fired, .shots = m.next_shot, .bloons = m.next_bloon };
    }
};

// Tactical rows must be reproducible from caller-declared anchors. Never
// append the selected action to a mask on a miss, as that leaks the label.
fn readConfig(a: Allocator, row: Node) !Config {
    if (!row.exists()) return .{};
    const config = try std.json.parseFromValueLeaky(Config, a, row.v, .{});
    for (try row.items("anchors")) |p| {
        if ((try p.keys()).len != 2 or !p.has("x") or !p.has("y")) return error.InvalidPoint;
    }
    try config.validate();
    return config;
}

const Recorder = struct {
    a: Allocator,
    policy: Config,
    steps: std.ArrayList(Step) = .empty,

    pub fn submit(self: *Recorder, m: *sim.Match, _: Node, q: sim.Action) !void {
        const v = try tactics.View.read(m, self.policy);
        _ = try Labels.lookup(v.core, q);
        const digest = try maskDigest(self.a, v, try tactics.PowerView.read(m));
        const action = Decision.from(m.data(), q);
        const tick = m.tick;
        try m.apply(q);
        try self.steps.append(self.a, .{ .action = action, .tick = tick, .mask = digest, .after = try timedFingerprint(m, self.a, action) });
    }
};

// Numeric policy rows contain only f32, so the digest includes the exact
// values seen by the C client. Never hash a padded C action struct.
fn maskDigest(a: Allocator, v: tactics.View, powers: tactics.PowerView) ![]const u8 {
    var h = std.hash.Wyhash.init(0);
    const c = v.core;
    h.update(std.mem.asBytes(&c.global));
    h.update(std.mem.asBytes(&v.live));
    inline for (.{
        c.towers[0..c.tower_count],      c.groups[0..c.group_count],   c.shop[0..c.shop_count],
        c.choices[0..c.count],           v.controls[0..c.tower_count], v.arguments[0..v.argument_count],
        v.abilities[0..v.ability_count], v.bloons[0..v.bloon_count],   v.projectiles[0..v.projectile_count],
        v.items[0..v.item_count],        v.units[0..v.unit_count],     v.spells[0..v.spell_count],
        v.pets[0..v.pet_count],          v.objects[0..v.object_count],
    }) |rows| {
        h.update(std.mem.asBytes(&rows.len));
        h.update(std.mem.sliceAsBytes(rows));
    }
    if (powers.power_count > 0) inline for (.{
        powers.powers[0..powers.power_count], powers.devices[0..powers.device_count], powers.drops[0..powers.drop_count],
    }) |rows| {
        h.update(std.mem.asBytes(&rows.len));
        h.update(std.mem.sliceAsBytes(rows));
    };
    return std.fmt.allocPrint(a, "{x:0>16}", .{h.final()});
}

// The selected seed and point vocabulary are part of the episode, even
// when a short prefix has yet to consume randomness or offer a paid upgrade.
fn initialTimed(m: *sim.Match, a: Allocator, seed: i32, policy: Config) ![]const u8 {
    var h = std.hash.Wyhash.init(0);
    h.update(std.mem.asBytes(&seed));
    h.update(try std.json.Stringify.valueAlloc(a, policy, .{}));
    h.update(try fingerprint(m, a));
    return std.fmt.allocPrint(a, "{x:0>16}", .{h.final()});
}

fn timedFingerprint(m: *sim.Match, a: Allocator, q: ?Decision) ![]const u8 {
    var h = std.hash.Wyhash.init(0);
    if (q) |command| h.update(try std.json.Stringify.valueAlloc(a, command, .{ .emit_null_optional_fields = false }));
    h.update(try fingerprint(m, a));
    const f = try observe.Frame.read(m, true);
    inline for (.{ "clock", "next_id", "bloon_count", "shot_count", "fire_count" }) |key| h.update(std.mem.asBytes(&@field(f, key)));
    for (f.bloons[0..f.bloon_count]) |*b| inline for (@typeInfo(observe.Enemy).@"struct".field_names) |key| h.update(std.mem.asBytes(&@field(b, key)));
    for (f.shots[0..f.shot_count]) |*p| inline for (@typeInfo(observe.Shot).@"struct".field_names) |key| h.update(std.mem.asBytes(&@field(p, key)));
    h.update(std.mem.sliceAsBytes(f.weapons[0..f.fire_count]));
    return std.fmt.allocPrint(a, "{x:0>16}", .{h.final()});
}

fn fingerprint(m: *sim.Match, a: Allocator) ![]const u8 {
    const json = try observe.state(m);
    var hash = std.hash.Wyhash.init(0);
    hash.update(json);
    hash.update(std.mem.asBytes(&m.rng.draws));
    hash.update(std.mem.asBytes(&m.frames_fired));
    hash.update(std.mem.asBytes(&m.next_bloon));
    hash.update(std.mem.asBytes(&m.next_shot));
    return std.fmt.allocPrint(a, "{x:0>16}", .{hash.final()});
}

pub const Step = struct {
    action: Decision,
    after: []const u8,
    tick: ?u32 = null,
    mask: ?[]const u8 = null,
};

pub const Trace = struct {
    schema: u32 = 1,
    snapshot: []const u8,
    models: []const u8,
    seed: i32,
    initial: []const u8,
    steps: []const Step,
    result: Result,
    policy: ?Config = null,
    final: ?[]const u8 = null,

    pub fn record(c: *graph.Catalog, a: Allocator, seed: i32, plan: bool) !Trace {
        const m = try sim.Match.create(c, seed);
        defer m.destroy();
        const d = m.data();
        const initial = try fingerprint(m, a);
        var steps: std.ArrayList(Step) = .empty;
        while (true) {
            if (m.phase != .playing or m.number - d.start >= d.rounds.len) break;
            if (steps.items.len >= limit) return error.DecisionLimit;
            const q = if (plan) try @import("planner.zig").choose(m) else blk: {
                const v = try View.read(m);
                if (v.count == 0) return error.NoDecision;
                break :blk v.actions[v.greedy];
            };
            try run(m, q);
            try steps.append(a, .{ .action = Decision.from(d, q), .after = try fingerprint(m, a) });
        }
        return .{ .snapshot = d.snapshot_hash, .models = d.models_hash, .seed = seed, .initial = initial, .steps = steps.items, .result = Result.of(m) };
    }

    fn run(m: *sim.Match, q: sim.Action) !void {
        try m.apply(q);
        if (m.active) {
            try m.advance(@import("../catalog/model.zig").max_frames, true);
            if (m.active) return error.RoundLimit;
        }
    }

    pub fn timed(c: *graph.Catalog, a: Allocator, bytes: []const u8) !Trace {
        return timedWithSeed(c, a, bytes, null);
    }

    pub fn timedWithSeed(c: *graph.Catalog, a: Allocator, bytes: []const u8, override: ?i32) !Trace {
        var input = try micro.request(a, bytes);
        const policy = try readConfig(a, input.get("policy"));
        if (input.has("policy")) _ = input.v.object.orderedRemove("policy");
        const scripted_seed = try input.read(?i32, "seed");
        const seed = override orelse scripted_seed orelse c.data.setup.seed;
        const m = try sim.Match.create(c, seed);
        defer m.destroy();
        const initial = try initialTimed(m, a, seed, policy);
        var recorder = Recorder{ .a = a, .policy = policy };
        const result = (try micro.execute(a, m, input, &recorder)).status;
        if (result != .submitted) {
            std.log.err("Program stopped at {d} after {d} commands ({s})", .{ m.tick, recorder.steps.items.len, @tagName(result) });
            return error.IncompleteProgram;
        }
        return .{
            .schema = 2,
            .snapshot = c.data.snapshot_hash,
            .models = c.data.models_hash,
            .seed = seed,
            .initial = initial,
            .steps = recorder.steps.items,
            .result = Result.of(m),
            .policy = policy,
            .final = try timedFingerprint(m, a, null),
        };
    }

    pub fn verify(t: Trace, c: *graph.Catalog, a: Allocator) !void {
        if (t.schema == 2) return t.replayTimed(c, a, null, null);
        if (t.policy != null or t.final != null) return error.TraceMismatch;
        if (t.schema != 1 or t.steps.len == 0 or t.steps.len > limit or
            !std.mem.eql(u8, t.snapshot, c.data.snapshot_hash) or !std.mem.eql(u8, t.models, c.data.models_hash))
            return error.TraceMismatch;
        const m = try sim.Match.create(c, t.seed);
        defer m.destroy();
        if (!std.mem.eql(u8, t.initial, try fingerprint(m, a))) return error.InitialMismatch;
        for (t.steps, 1..) |step, i| {
            if (step.tick != null or step.mask != null) return error.TraceMismatch;
            const q = try step.action.action(&c.data);
            _ = try Labels.lookup(try View.read(m), q);
            try run(m, q);
            if (!std.mem.eql(u8, step.after, try fingerprint(m, a))) {
                std.log.err("First divergent decision {d} at tick {d}", .{ i, m.tick });
                return error.ReplayMismatch;
            }
        }
        if (!std.meta.eql(t.result, Result.of(m))) return error.OutcomeMismatch;
        if ((try View.read(m)).count != 0) return error.IncompleteTrace;
    }

    /// Repeat a timed trace with an arena rebuild in each sufficiently long
    /// round. Keep all original mask, decision and final state checks.
    pub fn checkpoints(t: Trace, c: *graph.Catalog, a: Allocator, frame: u32) !u32 {
        if (t.schema != 2 or frame == 0 or frame > model.max_frames) return error.InvalidCheckpoint;
        var probe = Checkpoint{ .frame = frame };
        try t.replayTimed(c, a, null, &probe);
        if (probe.count == 0) return error.NoCheckpoints;
        return probe.count;
    }

    const Checkpoint = struct {
        frame: u32,
        count: u32 = 0,
        previous: ?u32 = null,

        fn advance(slot: **sim.Match, ticks: u32, probe: ?*Checkpoint) !void {
            const m = slot.*;
            const p = probe orelse return m.advance(ticks, false);
            const before = p.frame -| m.frame;
            if (!m.active or p.previous == m.number or before >= ticks) return m.advance(ticks, false);
            const round = m.number;
            if (before > 0) try m.advance(before, false);
            if (m.active and m.number == round) {
                slot.* = try m.fork();
                m.destroy();
                p.previous = round;
                p.count += 1;
            }
            try slot.*.advance(ticks - before, false);
        }
    };

    fn replayTimed(t: Trace, c: *graph.Catalog, a: Allocator, writer: ?*Writer, probe: ?*Checkpoint) !void {
        const policy = t.policy orelse return error.TraceMismatch;
        const final = t.final orelse return error.TraceMismatch;
        try policy.validate();
        if (t.steps.len == 0 or t.steps.len > limit or t.result.tick < c.data.setup.tick or t.result.tick - c.data.setup.tick > model.max_frames or
            !std.mem.eql(u8, t.snapshot, c.data.snapshot_hash) or !std.mem.eql(u8, t.models, c.data.models_hash)) return error.TraceMismatch;
        var m = try sim.Match.create(c, t.seed);
        defer m.destroy();
        if (!std.mem.eql(u8, t.initial, try initialTimed(m, a, t.seed, policy))) return error.InitialMismatch;
        const rows = Labels{ .catalog = &c.data, .seed = t.seed, .outcome = t.result.phase };
        for (t.steps, 0..) |step, i| {
            errdefer std.log.err("Tactical decision {d} at tick {d}", .{ i, m.tick });
            const tick = step.tick orelse return error.TraceMismatch;
            const mask = step.mask orelse return error.TraceMismatch;
            if (tick < m.tick or tick > t.result.tick or (m.active and tick == m.tick and i > 0)) return error.InvalidTiming;
            const elapsed = tick - m.tick;
            if (elapsed != 0) try Checkpoint.advance(&m, elapsed, probe);
            if (tick != m.tick) return error.InvalidTiming;
            const q = try step.action.action(&c.data);
            const v = try tactics.View.read(m, policy);
            const index = try Labels.lookup(v.core, q);
            const powers = try tactics.PowerView.read(m);
            if (!std.mem.eql(u8, mask, try maskDigest(a, v, powers))) return error.MaskMismatch;
            if (writer) |w| try rows.writeTimed(w, v, powers, index, i, elapsed, mask, policy.controllerOnly);
            try m.apply(q);
            if (!std.mem.eql(u8, step.after, try timedFingerprint(m, a, step.action))) return error.ReplayMismatch;
        }
        try Checkpoint.advance(&m, t.result.tick - m.tick, probe);
        if (!std.meta.eql(t.result, Result.of(m)) or !std.mem.eql(u8, final, try timedFingerprint(m, a, null))) return error.OutcomeMismatch;
    }

    pub fn labels(t: Trace, c: *graph.Catalog, a: Allocator, w: *Writer) !void {
        try t.verify(c, a);
        if (t.schema == 2) return t.replayTimed(c, a, w, null);
        const m = try sim.Match.create(c, t.seed);
        defer m.destroy();
        const rows = Labels{ .catalog = &c.data, .seed = t.seed, .outcome = t.result.phase };
        var v = try View.read(m);
        for (t.steps, 0..) |step, i| {
            const index = try Labels.lookup(v, try step.action.action(&c.data));
            try rows.write(w, v, index, i);
            v = try v.step(m, index);
        }
    }
};

/// The two sources share a feature contract. Only verified observer traces
/// have an independent recording hash. Partial previews carry no outcome.
pub const Labels = struct {
    catalog: *const graph.Definition,
    seed: i32,
    outcome: sim.Phase,
    recording: ?[]const u8 = null,

    pub fn lookup(v: View, q: sim.Action) !u32 {
        for (v.actions[0..v.count], 0..) |action, i| {
            if (std.meta.eql(q, action)) return @intCast(i);
        }
        return error.OutsideMask;
    }

    fn writeTimed(t: Labels, w: *Writer, v: tactics.View, powers: tactics.PowerView, index: u32, i: usize, elapsed: u32, mask: []const u8, controller_only: bool) !void {
        const c = v.core;
        try line(w, .{
            .schema = 3,
            .abi = 4,
            .source = "offline",
            .snapshot = t.catalog.snapshot_hash,
            .models = t.catalog.models_hash,
            .seed = t.seed,
            .step = i,
            .elapsed = elapsed,
            .mask = mask,
            .controllerOnly = controller_only,
            .outcome = if (t.outcome != .playing) t.outcome else null,
            .global = c.global,
            .live = v.live,
            .towers = c.towers[0..c.tower_count],
            .controls = v.controls[0..c.tower_count],
            .groups = c.groups[0..c.group_count],
            .shop = c.shop[0..c.shop_count],
            .abilities = v.abilities[0..v.ability_count],
            .bloons = v.bloons[0..v.bloon_count],
            .projectiles = v.projectiles[0..v.projectile_count],
            .items = v.items[0..v.item_count],
            .units = v.units[0..v.unit_count],
            .spells = v.spells[0..v.spell_count],
            .pets = v.pets[0..v.pet_count],
            .objects = v.objects[0..v.object_count],
            .powers = powers.powers[0..powers.power_count],
            .devices = powers.devices[0..powers.device_count],
            .drops = powers.drops[0..powers.drop_count],
            .legal = c.choices[0..c.count],
            .argumentOffset = c.count - v.argument_count,
            .arguments = v.arguments[0..v.argument_count],
            .chosen = index,
        });
    }

    pub fn write(t: Labels, w: *Writer, v: View, index: u32, i: usize) !void {
        try line(w, .{
            .schema = 2,
            .abi = 4,
            .source = if (t.recording != null) "live-checked" else "offline",
            .recording = t.recording,
            .snapshot = t.catalog.snapshot_hash,
            .models = t.catalog.models_hash,
            .seed = t.seed,
            .step = i,
            .outcome = if (t.outcome != .playing) t.outcome else null,
            .global = v.global,
            .towers = v.towers[0..v.tower_count],
            .groups = v.groups[0..v.group_count],
            .shop = v.shop[0..v.shop_count],
            .legal = v.choices[0..v.count],
            .chosen = index,
        });
    }
};
