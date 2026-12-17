//! A private trace page owns its JSON only until the next host call.
//! Stream each event in host order. The first pass stages a new JSONL file,
//! and verification streams to a digest without duplicating the file.
const std = @import("std");
const common = @import("common.zig");
const Io = std.Io;
const Node = common.Node;
const Sha = std.crypto.hash.sha2.Sha256;

pub const round_ceiling = 1_000_000;
pub const default_limit = 100_000;

pub const Totals = struct {
    rounds: u32 = 0,
    sampledFrames: u64 = 0,
    weaponFires: u64 = 0,
    bloonStates: u64 = 0,
    shotStates: u64 = 0,
};

pub const Capture = struct {
    file: Io.File.Atomic,
    digest: ?[Sha.digest_length]u8 = null,
    totals: Totals = .{},

    pub fn open(c: common.Context, path: common.Text) !Capture {
        return .{ .file = try common.cwd().createFileAtomic(c.io, path, .{}) };
    }

    pub fn finish(self: *Capture, totals: Totals, digest: [Sha.digest_length]u8) !void {
        if (totals.rounds == 0) return error.MissingRounds;
        if (self.digest) |expected| {
            if (!std.mem.eql(u8, &digest, &expected) or !std.meta.eql(totals, self.totals))
                return error.PrivateFrameMismatch;
        } else {
            self.digest = digest;
            self.totals = totals;
        }
    }

    pub fn report(self: *const Capture, c: common.Context, path: common.Text) !Node {
        var row = try common.out.node(c.a, self.totals);
        const hex = std.fmt.bytesToHex(self.digest orelse return error.MissingRounds, .lower);
        try common.out.extend(c.a, &row, .{ .path = path, .sha256 = try c.a.dupe(u8, &hex) });
        return row;
    }
};

pub const Stream = struct {
    writer: *Io.Writer,
    page_size: u32 = 128,
    remaining: u32 = default_limit,
    totals: Totals = .{},

    pub fn start(self: *Stream, number: u32, tick: u32) !Round {
        // NativeGame.Act records the origin, but Trace starts at Tick().
        // Match Observer.OnRoundStart before any first-tick weapon callbacks.
        try @import("../offline/rollout.zig").line(self.writer, .{ .kind = "start", .round = number, .tick = tick });
        self.totals.rounds += 1;
        return .{ .stream = self, .number = number, .origin = tick, .tick = tick };
    }
};

// Only keep scalar diagnostics. The next response reuses the page arena.
pub const Survivors = struct {
    count: usize = 0,
    hp: f64 = 0,
    furthest: f64 = 0,

    pub fn report(self: Survivors, reason: anyerror, number: u32, tick: u32) void {
        std.log.err("{s}: round {d}, last tick {d}, surviving bloons {d}, total HP {d}, furthest distance {d}", .{
            @errorName(reason), number, tick, self.count, self.hp, self.furthest,
        });
    }

    pub fn measure(bloons: []const Node) !Survivors {
        var result = Survivors{};
        for (bloons) |bloon| {
            const hp = try bloon.read(f64, "hp");
            if (hp <= 0) continue;
            result.count += 1;
            result.hp += hp;
            result.furthest = @max(result.furthest, try bloon.read(f64, "distance"));
        }
        return result;
    }
};

pub const Round = struct {
    stream: *Stream,
    number: u32,
    origin: u32,
    tick: u32,
    ended: bool = false,
    survivors: Survivors = .{},

    pub fn requestSize(self: *const Round, until_gate: u32) !u32 {
        const remaining = round_ceiling -| (self.tick - self.origin);
        if (remaining == 0) return error.RoundTickCeiling;
        if (self.stream.remaining == 0) return error.RecordingBudgetExhausted;
        return @min(until_gate, self.stream.page_size, remaining, self.stream.remaining);
    }

    pub fn page(self: *Round, a: std.mem.Allocator, response: Node, requested: u32) !void {
        // The host may cut a page short after 16,000 entity samples.
        // Every completed tick has zero or more fires then one state event.
        const last = try response.read(u32, "tick");
        if (self.ended or last <= self.tick or last - self.tick > try self.requestSize(requested)) return error.ClockFailure;
        const length = last - self.tick;
        const totals = &self.stream.totals;
        for (try response.items("events")) |event| {
            if (self.ended or self.tick == last or try event.read(u32, "round") != self.number) return error.UnexpectedEvent;
            if (try event.read(u32, "tick") != self.tick + 1) return error.ClockFailure;
            const kind = try event.read(enum { fire, frame, end, defeat, victory }, "kind");
            if (kind == .fire) {
                _ = try event.read(u32, "RateFrames");
                _ = try event.read(i32, "animationOffsetFrames");
                totals.weaponFires += 1;
            } else {
                self.tick += 1;
                inline for (.{ "lives", "shield", "cash" }) |key| _ = try event.read(f64, key);
                if (kind == .frame) {
                    if (try event.read(u32, "frame") != self.tick - self.origin) return error.ClockFailure;
                    totals.sampledFrames += 1;
                    const bloons = try (try event.need("bloons")).list();
                    totals.bloonStates += bloons.len;
                    if (self.tick == last and (self.stream.remaining == length or last - self.origin == round_ceiling))
                        self.survivors = try Survivors.measure(bloons);
                    totals.shotStates += (try (try event.need("shots")).list()).len;
                } else self.ended = true;
            }
            try @import("../ingest/digest.zig").exportJson(a, self.stream.writer, event);
        }
        if (self.tick != last or try response.read(bool, "active") == self.ended) return error.IncompletePrivatePage;
        self.stream.remaining -= length;
    }
};

test "private pages preserve fire order across a short page, reject gaps and verify without appending" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var capture = Capture{ .file = try tmp.dir.createFileAtomic(io, "round.jsonl", .{}) };
    defer capture.file.deinit(io);
    const page = try Node.parse(a,
        \\{"active":true,"tick":11,"events":[
        \\ {"kind":"fire","round":3,"tick":11,"name":"A","RateFrames":12,"animationOffsetFrames":1},
        \\ {"kind":"fire","round":3,"tick":11,"name":"B","RateFrames":9,"animationOffsetFrames":-60},
        \\ {"kind":"frame","round":3,"tick":11,"frame":1,"lives":20,"shield":0,"cash":1,"bloons":[{"id":82}],"shots":[]}]}
    );
    const end = try Node.parse(a,
        \\{"active":false,"tick":12,"events":[{"kind":"end","round":3,"tick":12,"lives":20,"shield":0,"cash":105}]}
    );
    const gap = try Node.parse(a,
        \\{"active":true,"tick":13,"events":[]}
    );
    var buf: [97]u8 = undefined;
    var hash_buf: [31]u8 = undefined;
    var output = capture.file.file.writerStreaming(io, &buf);
    var discard = Io.Writer.Discarding.init(&buf);
    for ([_]*Io.Writer{ &output.interface, &discard.writer }) |sink| {
        var hashed = sink.hashed(Sha.init(.{}), &hash_buf);
        var stream = Stream{ .writer = &hashed.writer, .remaining = 3, .page_size = 1024 };
        var round = try stream.start(3, 10);
        try std.testing.expectEqual(3, try round.requestSize(1024));
        try round.page(a, page, 1024);
        try std.testing.expectEqual(2, try round.requestSize(1024));
        try std.testing.expectError(error.IncompletePrivatePage, round.page(a, gap, 1024));
        stream.remaining = 1;
        try std.testing.expectEqual(1, try round.requestSize(1024));
        try std.testing.expectError(error.ClockFailure, round.page(a, gap, 1024));
        try round.page(a, end, 1024);
        try std.testing.expect(round.ended);
        try std.testing.expectError(error.RecordingBudgetExhausted, round.requestSize(1024));
        try hashed.writer.flush();
        try sink.flush();
        try capture.finish(stream.totals, hashed.hasher.finalResult());
    }
    try std.testing.expectError(error.PrivateFrameMismatch, capture.finish(capture.totals, @splat(0)));
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "round.jsonl", .{}));
    try capture.file.link(io);
    const bytes = try tmp.dir.readFileAlloc(io, "round.jsonl", a, .limited(4096));
    var digest: [Sha.digest_length]u8 = undefined;
    Sha.hash(bytes, &digest, .{});
    try std.testing.expectEqualSlices(u8, &capture.digest.?, &digest);
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    const origin = try Node.parse(a, lines.next().?);
    try std.testing.expect(origin.get("kind").is("start") and try origin.read(u32, "tick") == 10);
    for (try page.items("events")) |expected| try std.testing.expect(common.equal(expected, try Node.parse(a, lines.next().?)));
    try std.testing.expect(common.equal((try end.items("events"))[0], try Node.parse(a, lines.next().?)));
    try std.testing.expect(lines.next() == null);
}
