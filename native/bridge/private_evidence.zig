//! Compare the private game's ordered event stream directly with observer
//! evidence. This comparison keeps entity identity and factory order. The
//! independent Zig simulator uses the less strict native/evidence.zig schema.
const std = @import("std");
const Io = std.Io;
const common = @import("common.zig");
const Session = @import("private.zig").Session;
const Ids = @import("../replay/evidence.zig").Ids;
const Report = @import("../replay/evidence.zig").Report;
const Text = common.Text;
const Node = common.Node;
const out = common.out;

const Stream = struct {
    reader: Io.File.Reader,
    scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    round: u32 = 0,
    tick: u32 = 0,
    line: usize = 0,
    fn open(c: common.Context, path: Text) !Stream {
        const buf = try c.a.alloc(u8, 65536);
        const f = try common.cwd().openFile(c.io, path, .{});
        return .{ .reader = f.readerStreaming(c.io, buf) };
    }
    fn close(self: *Stream, c: common.Context) void {
        self.scratch.deinit();
        self.reader.file.close(c.io);
    }
    fn next(self: *Stream) !?Node {
        _ = self.scratch.reset(.retain_capacity);
        const a = self.scratch.allocator();
        const r = &self.reader.interface;
        const text = (r.takeDelimiter('\n') catch |err| switch (err) {
            error.ReadFailed => return err,
            error.StreamTooLong => blk: {
                var buf = Io.Writer.Allocating.init(a);
                _ = try r.streamDelimiterLimit(&buf.writer, '\n', .limited(64 * 1024 * 1024));
                if (r.bufferedLen() != 0) r.toss(1);
                break :blk buf.written();
            },
        }) orelse return null;
        self.line += 1;
        errdefer std.log.err("Invalid evidence line {d}", .{self.line});
        const n = try Node.parse(a, @import("../assets/source.zig").bom(text));
        const round = try n.read(u32, "round");
        const tick = try n.read(u32, "tick");
        if (round < self.round or tick < self.tick) return error.OutOfOrderEvidence;
        self.round = round;
        self.tick = tick;
        return n;
    }
};

fn boundary(s: *Session, expected: Node, ids: *Ids) !void {
    try s.sync(try expected.read(u32, "tick"));
    const a = s.c.a;
    const local = try common.summary(a, s.state);
    const towers = try local.items("towers");
    const watched = try expected.items("towers");
    if (towers.len != watched.len) return error.TowerCountMismatch;
    var adapted = try out.copy(a, expected);
    var rows = out.array(a);
    for (towers, watched) |p, q| {
        const origin = try q.read(u32, "id");
        const current = try p.read(u32, "id");
        if (!ids.contains(origin)) {
            var values = ids.valueIterator();
            while (values.next()) |value| if (value.* == current) return error.DuplicateTowerId;
            try ids.put(a, origin, current);
        }
        var row = try out.copy(a, q);
        try out.put(a, &row, "id", ids.get(origin).?);
        try out.add(a, &rows, row);
    }
    try out.put(a, &adapted, "towers", rows);
    try common.check("boundary", local, adapted);
}

fn compareRound(s: *Session, stream: *Stream, ids: *const Ids) !Report {
    const start = try stream.next() orelse return error.MissingRoundStart;
    const round = try s.round();
    if (!start.get("kind").is("start") or stream.round != round) return error.UnexpectedRound;
    const origin = stream.tick;
    try s.sync(origin);
    try s.apply(try out.node(s.c.a, .{ .op = "start" }));
    var report = Report{ .round = round };
    var last = origin;
    var ended = false;
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    var temp = s.c;
    temp.a = scratch.allocator();
    while (true) {
        _ = scratch.reset(.retain_capacity);
        const page = try s.channel.call(temp, .{ .op = "trace", .ticks = 128 });
        const tick = try page.read(u32, "tick");
        if (tick <= last or tick - last > 128 or tick - origin > 1_000_000) return error.InvalidClock;
        last = tick;
        for (try page.items("events")) |actual| {
            var expected = try stream.next() orelse return error.TruncatedEvidence;
            errdefer std.log.err("Private round {d}, tick {d}, observer line {d}", .{ round, stream.tick, stream.line });
            if (stream.round != round or ended) return error.UnexpectedEvent;
            const kind = try actual.read(enum { frame, fire, end, victory, defeat }, "kind");
            switch (kind) {
                .frame => {
                    for (try out.rows(&expected, "shots")) |*shot| {
                        const owner = try shot.read(i64, "tower");
                        if (ids.get(owner)) |id| try out.put(stream.scratch.allocator(), shot, "tower", id);
                    }
                    report.sampledFrames += 1;
                    report.bloonStates += (try actual.items("bloons")).len;
                    report.shotStates += (try actual.items("shots")).len;
                },
                .fire => report.weaponFires += 1,
                .end, .victory, .defeat => ended = true,
            }
            try common.check(@tagName(kind), actual, expected);
        }
        if (!try page.read(bool, "active")) break;
    }
    if (!ended) return error.MissingRoundEnd;
    try s.refresh();
    report.ticks = last - origin;
    if (try s.tick() != last or report.sampledFrames + 1 != report.ticks) return error.MissingFrames;
    return report;
}

pub fn compare(s: *Session, trace: Node, frames: Text, changes: ?Text) !Node {
    const c = s.c;
    if (try trace.read(u32, "schema") != 1 or !common.equal(trace.get("meta"), s.snapshot.get("meta"))) return error.UnrelatedRecording;
    var stream = try Stream.open(c, frames);
    defer stream.close(c);
    var mutations = if (changes) |name| try Stream.open(c, name) else null;
    defer if (mutations) |*v| v.close(c);
    var ids = Ids.empty;
    var reports = out.array(c.a);
    const rows = try trace.items("steps");
    if (rows.len == 0 or rows.len > 10_000) return error.InvalidActionCount;
    try boundary(s, trace.get("initial"), &ids);
    for (rows, 0..) |row, i| {
        errdefer std.log.err("Evidence mismatch at decision {d}", .{i + 1});
        const input = try @import("commands.zig").immediate(c.a, row.get("action"));
        const after = try row.need("after");
        const op = try input.str("op");
        if (common.eq(op, "start")) {
            try out.add(c.a, &reports, try compareRound(s, &stream, &ids));
        } else {
            var action = try out.copy(c.a, input);
            var when = try after.read(u32, "tick");
            if (mutations) |*v| {
                if (common.eq(op, "place") or common.eq(op, "upgrade") or common.eq(op, "sell")) {
                    const event = try v.next() orelse return error.MissingMutation;
                    if (!event.get("op").is(op) or v.round != try after.read(u32, "round")) return error.UnexpectedMutation;
                    const id = try event.read(u32, "id");
                    if (common.eq(op, "place")) {
                        if (ids.contains(id) or try common.id(after.get("towers"), id) == null) return error.UnexpectedTower;
                    } else if (try input.read(u32, "id") != id) return error.UnexpectedTower;
                    when = v.tick;
                }
            }
            if (action.has("id")) try out.put(c.a, &action, "id", ids.get(try input.read(u32, "id")) orelse return error.UnknownTower);
            try s.sync(when);
            try s.apply(action);
        }
        try boundary(s, after, &ids);
    }
    if (!reports.nonempty()) return error.MissingRounds;
    if (try stream.next() != null) return error.SurplusEvidence;
    if (mutations) |*v| if (try v.next() != null) return error.SurplusMutations;
    var changed: u32 = 0;
    var it = ids.iterator();
    while (it.next()) |entry| changed += @intFromBool(entry.key_ptr.* != entry.value_ptr.*);
    return out.node(c.a, .{ .decisions = rows.len, .phase = try s.state.str("phase"), .rounds = reports, .tick = try s.tick(), .remappedTowers = changed, .mutationTimes = changes != null });
}
