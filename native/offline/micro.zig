//! Timed BloonsAgent commands for a private match. Validate the complete
//! input first. Waiting may advance a round but never starts one implicitly.
const std = @import("std");
const sim = @import("../sim/match.zig");
const catalog = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");
const json = @import("../ingest/json.zig");
const Node = json.Node;
const Text = json.Text;
const Allocator = std.mem.Allocator;

// A local trace can cover a complete campaign. The companion's 128
// command wire limit is enforced independently in the bridge.
const rounds = @import("round_program.zig");
pub const max_steps = rounds.max_steps;

const Gate = struct {
    round: u32 = 0,
    frame: u32 = 0,
    delay: u32 = 0,
    timeout: u32 = 600,
    cash: u32 = 0,
    bloon: ?Text = null,
    wait_ready: bool = true,

    fn met(g: Gate, m: *const sim.Match, action: sim.Action) !bool {
        if (m.cash < @as(f64, @floatFromInt(g.cash))) return false;
        if (g.bloon) |key| {
            const w = if (m.world) |*v| v else return false;
            for (w.bloons.items) |b| {
                if (b.hp == 0) continue;
                const layer = m.data().info[b.layer];
                if (json.eq(layer.name, key) or json.eq(layer.base, key)) break;
            } else return false;
        }
        if (!g.wait_ready or action.op != @backingInt(sim.Op.ability)) return true;
        const slot = m.abilities.get(action.id) orelse return error.UnknownAbility;
        return slot.usable(m);
    }
};

const Step = struct {
    gate: Gate,
    action: sim.Action,
    command: Node,
};

fn fields(row: Node, list: []const Text) !void {
    for (try row.keys()) |key| {
        for (list) |name| {
            if (json.eq(name, key)) break;
        } else return error.UnexpectedArguments;
    }
}

pub fn decode(_: Allocator, d: *const catalog.Definition, row: Node) !sim.Action {
    return (try @import("../actions/command.zig").Decision.parse(row)).action(d);
}

fn compile(a: Allocator, m: *const sim.Match, input: Node) ![]const Step {
    const rows = if (input.has("startThrough"))
        try rounds.expand(a, input, m.number, m.data().end)
    else
        try input.items("steps");
    if (rows.len == 0 or rows.len > max_steps) return error.InvalidPlanLength;
    var last = m.number;
    const steps = try a.alloc(Step, rows.len);
    for (steps, rows, 0..) |*s, source, i| {
        errdefer std.log.err("Invalid command {d}", .{i});
        const wait_ready = source.has("wait_ready");
        var row = source;
        var gate = Gate{};
        inline for (comptime std.meta.fieldNames(Gate)) |key| if (row.has(key)) {
            @field(gate, key) = try row.read(@FieldType(Gate, key), key);
            _ = row.v.object.orderedRemove(key);
        };
        const action = try decode(a, m.data(), row);
        if (wait_ready and action.op != @backingInt(sim.Op.ability)) return error.InvalidAbilityGate;
        if (gate.round > 10000 or gate.frame > 360000 or gate.delay > 360000 or gate.timeout > 360000 or gate.cash > 100000000) return error.InvalidTiming;
        if (gate.round != 0 and gate.round < last) return error.InvalidRoundOrder;
        if (gate.frame != 0 and (gate.round == 0 or action.op == @backingInt(sim.Op.start))) return error.InvalidFrame;
        if (gate.round > 0) last = gate.round;
        s.* = .{ .gate = gate, .action = action, .command = row };
    }
    return steps;
}

pub const Status = enum { submitted, match_ended, missed_round, armed, budget, timeout };
const Record = struct { action: std.json.Value, tick: u32, round: u32, frame: u32 };

fn run(m: *sim.Match, steps: []const Step, recorder: anytype, limit: u32) !Status {
    var last = m.tick;
    for (steps, 0..) |step, i| {
        errdefer std.log.err("Command {d} ({s}) at tick {d}", .{ i, step.command.str("op") catch "?", m.tick });
        const g = step.gate;
        var eligible: ?u32 = null;
        while (true) {
            if (m.phase != .playing) return .match_ended;
            if (g.round != 0 and m.number > g.round) return .missed_round;
            var wait = last +| g.delay -| m.tick;
            if (m.number < g.round or g.frame != 0 and !m.active) {
                if (!m.active) return .armed;
                wait = @min(4096, limit -| m.tick);
                if (wait == 0) return .budget;
            } else if (g.frame != 0) wait = @max(wait, g.frame -| m.frame);
            if (i > 0 and m.active and m.tick == last) wait = @max(1, wait);
            if (wait == 0) {
                if (eligible == null) eligible = m.tick;
                if (m.tick - eligible.? > g.timeout) return .timeout;
                if (try g.met(m, step.action)) {
                    last = m.tick;
                    try recorder.submit(m, step.command, step.action);
                    break;
                }
                wait = 1;
            }
            if (m.tick >= limit) return .budget;
            try m.advance(@min(wait, limit - m.tick), m.active);
        }
    }
    return .submitted;
}

pub fn request(a: Allocator, bytes: Text) !Node {
    const source = try Node.parse(a, bytes);
    return if (source.v == .array) try @import("../assets/output.zig").node(a, .{ .steps = source }) else source;
}

// Replayable demonstrations run the same gate scheduler as simulate.
// A recorder receives each command only once its full gate has passed.
pub fn execute(a: Allocator, m: *sim.Match, input: Node, recorder: anytype) !struct { status: Status, total: usize } {
    try fields(input, &.{ "seed", "budget", "steps", "afterTicks", "untilIdle", "startThrough" });
    const budget = try input.value(u32, "budget", model.max_frames);
    const until = try input.flag("untilIdle");
    const after = try input.value(u32, "afterTicks", if (input.has("startThrough") and until) budget else 0);
    if (budget > model.max_frames or after > budget) return error.InvalidBudget;
    const steps = try compile(a, m, input);
    const origin = m.tick;
    const result = try run(m, steps, recorder, origin +| budget);
    if (result == .submitted) try m.advance(@min(after, budget - (m.tick - origin)), until);
    return .{ .status = result, .total = steps.len };
}

const Recorder = struct {
    alloc: Allocator,
    records: std.ArrayList(Record) = .empty,

    pub fn submit(self: *Recorder, m: *sim.Match, command: Node, action: sim.Action) !void {
        try self.records.append(self.alloc, .{ .tick = m.tick, .round = m.number, .frame = m.frame, .action = command.v });
        try m.apply(action);
    }
};

pub fn simulate(a: Allocator, c: *catalog.Catalog, bytes: Text, writer: *std.Io.Writer) !void {
    const input = try request(a, bytes);
    const m = try sim.Match.create(c, try input.read(?i32, "seed"));
    defer m.destroy();
    var recorder: Recorder = .{ .alloc = a };
    const result = try execute(a, m, input, &recorder);
    const state = try Node.parse(a, try @import("../replay/observe.zig").state(m));
    try @import("rollout.zig").line(writer, .{
        .schema = 1,
        .status = result.status,
        .index = recorder.records.items.len,
        .total = result.total,
        .tick = m.tick,
        .elapsed = m.tick - c.data.setup.tick,
        .submitted = recorder.records.items,
        .after = state.v,
    });
}
