//! One fake transport exercises the actual capture path and wire framing.
//! No named pipe, executable checkout or running game is required.
const std = @import("std");
const common = @import("common.zig");
const live = @import("live.zig");
const pipe = @import("pipe.zig");
const out = common.out;
const Node = common.Node;

const Companion = struct {
    polls: u32 = 0,
    pages: u32 = 0,
    recover: bool = false,
    wrong_grid: bool = false,

    pub fn call(self: *Companion, c: common.Context, request: Node) !Node {
        const a = c.a;
        const bytes = try pipe.packet(a, request);
        try std.testing.expectEqual(bytes.len - 4, std.mem.readInt(u32, bytes[0..4], .little));
        const q = try Node.parse(a, bytes[4..]);
        const op = q.get("op");
        if (self.polls == 0) {
            try std.testing.expect(op.is("state") and !q.has("match"));
        } else try std.testing.expect(q.get("match").is("solo"));
        var response = out.object();
        if (op.is("state")) {
            self.polls += 1;
            response = try out.node(a, .{
                .inMatch = true,
                .match = "solo",
                .coop = false,
                .version = "test",
                .phase = "playing",
                .terminal = false,
                .paused = false,
                .popup = false,
                .menu = "",
                .autoStart = false,
                .active = false,
                .micro = null,
                .seq = 6,
                .player = 1,
                .recoveries = @intFromBool(self.recover and self.polls == 3),
                .difficulty = "Medium",
                .map = "Plateau",
                .mode = "Medium",
                .hero = null,
                .round = 1,
                .startRound = 1,
                .endRound = 43,
                .tick = self.polls,
                .frame = 0,
                .lives = 50,
                .shield = 0,
                .availableCash = 300,
                .fast = false,
                .towers = out.array(a),
                .abilities = out.array(a),
            });
        } else if (op.is("map")) {
            response = try out.node(a, .{ .map = "Plateau", .paths = out.array(a) });
        } else if (op.is("shop")) {
            response = out.array(a);
            try out.add(a, &response, .{ .tower = "Needle", .available = true });
        } else if (op.is("rounds")) {
            const count = try q.read(u32, "count");
            const start = try q.read(u32, "start");
            try std.testing.expect(count <= 20 and start == 1 + 20 * self.pages);
            self.pages += 1;
            response = out.array(a);
            for (0..count) |i| try out.add(a, &response, .{ .round = start + i, .groups = out.array(a) });
        } else if (op.is("placements")) {
            try out.put(a, &response, "BaseId", if (self.wrong_grid) @as([]const u8, "Other") else try q.str("tower"));
            var points = out.array(a);
            for (try q.items("points")) |p| {
                var site = try out.copy(a, p);
                try out.put(a, &site, "valid", true);
                try out.add(a, &points, site);
            }
            try out.put(a, &response, "points", points);
        } else return error.UnexpectedRequest;
        return pipe.unwrap(try out.node(a, .{ .ok = true, .result = response }));
    }
};

test "paginated solo capture verifies attachment after the last placement probe" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const c = common.Context{ .a = arena.allocator(), .io = std.testing.io, .w = undefined, .env = undefined };
    const options = live.Options{ .patch = "example", .source = "custom", .revision = "test", .all = true, .rounds = 60 };
    var clean = Companion{};
    const snapshot = try live.capture(c, &clean, options);
    try std.testing.expectEqual(43, (try snapshot.items("rounds")).len);
    try std.testing.expectEqual(165, (try snapshot.get("placements").items("Needle")).len);
    try std.testing.expectEqual(3, clean.pages);
    var recovered = Companion{ .recover = true };
    try std.testing.expectError(error.AttachmentChanged, live.capture(c, &recovered, options));
    var wrong = Companion{ .wrong_grid = true };
    try std.testing.expectError(error.UnexpectedPlacementTower, live.capture(c, &wrong, options));
}

const commands = @import("commands.zig");
const frames = @import("private_frames.zig");
const channel = @import("channel.zig");
const rounds = @import("rounds.zig");
const Session = @import("private.zig").Session;
const Options = @import("headless.zig").Options;

test "private Paragon investment, both merge ordinals and pet coordinates survive wire binding" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const program = try Node.parse(a,
        \\{"startThrough":1,"untilIdle":true,"steps":[
        \\ {"op":"place","tower":"BeastHandler","x":0,"y":3},
        \\ {"op":"place","tower":"BeastHandler","x":20,"y":4},
        \\ {"op":"place","tower":"DartMonkey","x":40,"y":0},
        \\ {"op":"paragon","id":3,"cashInvestment":123456},
        \\ {"op":"merge","id":2,"target":1,"path":1,"round":1,"frame":2},
        \\ {"op":"pet","id":1,"path":1,"x":12.5,"y":-4}]}
    );
    const orders = try commands.program(a, program, 1, 1);
    const ids = [_]?u32{ 88, 12, 52 };
    const paragon = try rounds.bindPlacements(a, orders[3], &ids);
    try std.testing.expectEqual(52, try paragon.read(u32, "id"));
    try std.testing.expectEqual(123456, try paragon.read(u32, "cashInvestment"));
    const zero = try commands.immediate(a, try out.node(a, .{ .op = "paragon", .id = 3 }));
    try std.testing.expectEqual(0, try zero.read(u32, "cashInvestment"));
    const merge = try rounds.bindPlacements(a, orders[5], &ids);
    try std.testing.expect(common.equal(merge, try out.node(a, .{ .op = "merge", .id = 12, .target = 88, .path = 1 })));
    try std.testing.expectError(error.SoldTower, rounds.bindPlacements(a, orders[5], &.{ null, 12, 52 }));
    const pet = try rounds.bindPlacements(a, orders[6], &ids);
    try std.testing.expect(common.equal(pet, try out.node(a, .{ .op = "pet", .id = 88, .path = 1, .x = 12.5, .y = -4 })));
    try std.testing.expectError(error.InvalidPath, commands.immediate(a, try out.node(a, .{ .op = "pet", .id = 1, .path = 3, .x = 0, .y = 0 })));
    try std.testing.expectError(error.InvalidMerge, commands.immediate(a, try out.node(a, .{ .op = "merge", .id = 1, .target = 1, .path = 0 })));
    try std.testing.expectError(error.InvalidInvestment, commands.immediate(a, try out.node(a, .{ .op = "paragon", .id = 3, .cashInvestment = 0xffffffff })));
    try std.testing.expectError(error.UnknownPlacement, commands.program(a, try Node.parse(a,
        \\{"startThrough":1,"untilIdle":true,"steps":[{"op":"place","tower":"BeastHandler","x":1,"y":1},{"op":"merge","id":1,"target":2,"path":0}]}
    ), 1, 1));
}

test "private hero reset replaces only the hero slot and uses the assembled boss calendar" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = common.Context{ .a = a, .io = std.testing.io, .w = undefined, .env = undefined };
    const args = [_]common.Text{ "--session", "test", "--snapshot", "capture" };
    const options = try Options.parse(c, &(args ++ .{ "--hero", "Psi", "--boss", "Lych", "--elite" }));
    try std.testing.expectError(error.MissingBoss, Options.parse(c, &(args ++ .{"--elite"})));
    try std.testing.expectError(error.RepeatedOption, Options.parse(c, &(args ++ .{ "--hero", "Psi", "--hero", "Quincy" })));
    const src = @import("../assets/source.zig");
    const layout = try out.node(a, .{ .map = "Logs" });
    const dart = .{ .tower = "DartMonkey", .hero = false, .available = true, .price = 200 };
    const snapshot = try out.node(a, .{
        .schema = 1,
        .geometry = layout,
        .geometryHash = try common.digest(a, layout),
        .meta = .{ .backend = "bloons-agent", .patch = src.build, .map = "Logs", .mode = "Hard", .difficulty = "Hard", .hero = "Quincy" },
        .state = .{ .startRound = 3 },
        .shop = .{ dart, .{ .tower = "Quincy", .hero = true, .available = true } },
    });
    var ch = channel.Channel{ .dir = undefined, .host = try out.node(a, .{
        .version = src.version,
        .map = "Logs",
        .mode = "Hard",
        .hero = "Quincy",
        .expected = .{ .difficulty = "Hard" },
        .session = "test",
        .doubleCash = false,
        .seed = 17,
        .heroVersion = 1,
        .bossVersion = 1,
    }) };
    var session = try Session.init(c, &ch, snapshot, options.hero);
    defer session.deinit();
    session.probe = .{ .first = 60, .last = 80, .cash = 5000, .lives = 100 };
    try session.setBoss(options.boss.?, options.elite);
    const reset = try session.resetRequest();
    try std.testing.expect(reset.get("hero").is("Psi") and reset.get("boss").is("Lych") and try reset.flag("elite"));
    try std.testing.expectEqual(17, try reset.read(i32, "seed"));
    try std.testing.expect(session.meta.get("hero").is("Psi") and snapshot.get("meta").get("hero").is("Quincy"));
    const stages = try session.meta.get("boss").items("stages");
    try std.testing.expectEqual(2, stages.len);
    try std.testing.expect(stages[0].get("bloon").is("LychElite2") and stages[1].get("bloon").is("LychElite3"));
    try session.verifyShop(try out.node(a, .{ dart, .{ .tower = "Psi", .hero = true, .available = true } }));
    try std.testing.expectError(error.InvalidHeroShop, session.verifyShop(snapshot.get("shop")));
    try std.testing.expectError(error.InvalidHeroShop, session.verifyShop(try out.node(a, .{ dart, .{ .tower = "Psi", .hero = true, .available = false } })));
    var original = try Session.init(c, &ch, snapshot, null);
    defer original.deinit();
    const plain = try original.resetRequest();
    try std.testing.expect(!plain.has("hero") and !plain.has("boss") and !plain.has("elite") and !plain.has("seed"));
}

test "private knowledge reset uses selectors or arrays and retains verified IDs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = common.Context{ .a = a, .io = std.testing.io, .w = undefined, .env = undefined };
    const args = [_]common.Text{ "--session", "test", "--snapshot", "capture", "--knowledge" };
    const hero = .{ .tower = "Quincy", .hero = true, .available = true, .price = 500 };
    const snapshot = try out.node(a, .{ .meta = .{ .hero = "Quincy" }, .shop = .{
        .{ .tower = "DartMonkey", .hero = false, .price = 200, .free = 0, .range = 32 }, hero,
    } });
    var session = Session{ .c = c, .snapshot = snapshot, .channel = undefined, .meta = try out.copy(a, snapshot.get("meta")) };
    defer session.deinit();
    const active = try out.node(a, .{ "ManaShield", "MoreCash" });
    for ([_]common.Text{ "all", "none", "MoreCash,ManaShield" }) |raw| {
        session.knowledge = (try Options.parse(c, &(args ++ .{raw}))).knowledge;
        const payload = try (try session.resetRequest()).need("knowledge");
        if (std.mem.indexOfScalar(u8, raw, ',') != null) {
            try std.testing.expect(common.equal(payload, try out.node(a, .{ "MoreCash", "ManaShield" })));
            try std.testing.expectError(error.MismatchedKnowledge, session.resolveKnowledge(try out.node(a, .{ "ManaShield", "Other" })));
        } else try std.testing.expect(payload.is(raw));
        const ids = if (payload.is("none")) out.array(a) else active;
        try session.resolveKnowledge(ids);
        try std.testing.expect(common.equal(ids, session.meta.get("knowledge")));
        session.state = try privateState(a, 0, false, false);
        try std.testing.expect(common.equal(ids, (try session.boundary()).get("knowledge")));
    }
    try session.verifyShop(try out.node(a, .{ .{ .tower = "DartMonkey", .hero = false, .price = 0, .free = 1, .range = 34 }, hero }));
    try std.testing.expectError(error.InvalidStock, session.verifyShop(try out.node(a, .{ .{ .tower = "DartMonkey", .hero = false, .price = -1, .free = 1, .range = 34 }, hero })));
    try std.testing.expectError(error.InvalidKnowledge, Options.parse(c, &(args ++ .{"ManaShield,,MoreCash"})));
    try std.testing.expectError(error.InvalidKnowledge, Options.parse(c, &(args ++ .{"all,ManaShield"})));
    try std.testing.expectError(error.DuplicateKnowledge, Options.parse(c, &(args ++ .{"MoreCash,MoreCash"})));
    try std.testing.expectError(error.RepeatedOption, Options.parse(c, &(args ++ .{ "none", "--knowledge", "all" })));
}

test "power actions normalize global points and bind TechBot placements only" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try Node.parse(a,
        \\{"startThrough":1,"untilIdle":true,"steps":[
        \\ {"op":"place","tower":"Quincy","x":0,"y":3},
        \\ {"op":"power","power":"RoadSpikes","x":15,"y":3},
        \\ {"op":"power","power":"TechBot","x":25,"y":4},
        \\ {"op":"link","id":2,"target":1},
        \\ {"op":"ambush","id":2,"x":-5,"y":8},
        \\ {"op":"link","id":2},{"op":"ambush","id":2}]}
    );
    const orders = try commands.program(a, input, 1, 1);
    try std.testing.expect(try commands.placement(orders[1].action) == null);
    try std.testing.expectEqualStrings("TechBot", (try commands.placement(orders[2].action)).?);
    const ids = [_]?u32{ 45, 98 };
    const link = try rounds.bindPlacements(a, orders[3], &ids);
    try std.testing.expect(common.equal(link, try out.node(a, .{ .op = "link", .id = 98, .target = 45 })));
    const zone = try rounds.bindPlacements(a, orders[4], &ids);
    try std.testing.expect(common.equal(zone, try out.node(a, .{ .op = "ambush", .id = 98, .x = -5, .y = 8 })));
    try std.testing.expectError(error.SoldTower, rounds.bindPlacements(a, orders[3], &.{ null, 98 }));
    for (orders[5..7]) |clear| try std.testing.expectEqual(98, try (try rounds.bindPlacements(a, clear, &ids)).read(u32, "id"));
    const global = try commands.immediate(a, try out.node(a, .{ .op = "power", .power = "SuperMonkeyStorm", .x = 0, .y = 0 }));
    try std.testing.expect(common.equal(global, try out.node(a, .{ .op = "power", .power = "SuperMonkeyStorm" })));
    const plan = try commands.Plan.parse(a, try Node.parse(a,
        \\[{"op":"power","power":"TimeStop","x":0,"y":0,"frame":4,"round":1}]
    ), 1);
    try std.testing.expect(common.equal(try plan.commands.at(0), try out.node(a, .{ .op = "power", .power = "DartTime", .frame = 4, .round = 1 })));
    try std.testing.expectError(error.MissingField, commands.immediate(a, try out.node(a, .{ .op = "power", .power = "TechBot" })));
    try std.testing.expectError(error.UnknownPower, commands.immediate(a, try out.node(a, .{ .op = "power", .power = "Other" })));
    try std.testing.expectError(error.InvalidPoint, commands.immediate(a, try out.node(a, .{ .op = "power", .power = "MonkeyBoost", .x = 1, .y = 0 })));
    try std.testing.expectError(error.UnexpectedArguments, commands.immediate(a, try out.node(a, .{ .op = "link", .id = 1, .x = 2 })));
    try std.testing.expectError(error.MissingField, commands.immediate(a, try out.node(a, .{ .op = "ambush", .id = 1, .x = 2 })));
    try std.testing.expectError(error.InvalidTechLink, commands.immediate(a, try out.node(a, .{ .op = "link", .id = 1, .target = 1 })));
    try std.testing.expectError(error.InvalidPoint, commands.immediate(a, try out.node(a, .{ .op = "ambush", .id = 1, .x = 151, .y = 0 })));
    try std.testing.expectError(error.UnexpectedAction, commands.sequence(a, try out.node(a, .{global}), true));
}

test "private timing fields stay off the action wire and only tower references are bound" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try Node.parse(a,
        \\{"startThrough":4,"untilIdle":true,"steps":[
        \\ {"op":"place","tower":"Psi","x":0,"y":0},
        \\ {"op":"level","id":1},
        \\ {"op":"place","tower":"DartMonkey","x":10,"y":5,"round":3,"frame":1},
        \\ {"op":"ability","id":88,"target":2,"delay":1,"timeout":12,"wait_ready":true},
        \\ {"op":"aim","id":2,"points":[{"x":3,"y":5}],"delay":2},
        \\ {"op":"collect","id":2},{"op":"collect"},{"op":"remove","id":333},
        \\ {"op":"item","item":"Totem","x":8,"y":9},{"op":"spell","spell":"Haste"},
        \\ {"op":"cursor","x":1,"y":2},{"op":"target","id":2},
        \\ {"op":"upgrade","id":2,"path":1},{"op":"sell","id":2},
        \\ {"op":"level","id":1,"round":4,"frame":0}]}
    );
    const steps = try commands.program(a, input, 3, 4);
    try std.testing.expectEqual(17, steps.len);
    try std.testing.expect(steps[2].action.get("op").is("start") and steps[15].action.get("op").is("start"));
    try std.testing.expectEqual(1, steps[3].frame);
    try std.testing.expectEqual(1, steps[4].delay);
    try std.testing.expectEqual(12, steps[4].timeout);
    try std.testing.expectEqualStrings("target", (try steps[4].placementFields())[0]);
    try std.testing.expectEqualStrings("id", (try steps[6].placementFields())[0]);
    try std.testing.expect((try steps[7].placementFields()).len == 0 and (try steps[8].placementFields()).len == 0);
    try std.testing.expect(!try steps[12].action.read(bool, "previous"));
    for (steps) |step| {
        const wire = try std.json.Stringify.valueAlloc(a, step.action.v, .{});
        try std.testing.expect(common.equal(step.action, try commands.immediate(a, try Node.parse(a, wire))));
    }
    try std.testing.expectError(error.UnknownPlacement, commands.program(a, try Node.parse(a,
        \\{"startThrough":1,"untilIdle":true,"steps":[{"op":"ability","id":7,"target":1,"delay":1}]}
    ), 1, 1));
    try std.testing.expectError(error.UnexpectedAction, commands.sequence(a, try Node.parse(a,
        \\[{"op":"ability","id":7}]
    ), true));
}

test "recording budget, per-round ceiling, host exception and bad clock stay distinct" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = common.Context{ .a = a, .io = std.testing.io, .w = undefined, .env = undefined };
    const args = [_]common.Text{ "--session", "test", "--snapshot", "input", "--micro", "plan" };
    const v = try Options.parse(c, &(args ++ .{ "--frames", "unused-test.jsonl", "--page", "512", "--record-limit", "1000000", "--verify" }));
    try std.testing.expectEqual(1_000_000, v.limit);
    try std.testing.expect(v.verify and v.page == 512);
    try std.testing.expectEqual(100_000, (try Options.parse(c, &args)).limit);
    try std.testing.expectError(error.InvalidEvidenceOptions, Options.parse(c, &(args ++ .{ "--page", "128" })));
    try std.testing.expectError(error.InvalidRecordLimit, Options.parse(c, &(args ++ .{ "--record-limit", "0" })));
    try std.testing.expectError(error.DuplicateOutput, Options.parse(c, &(args ++ .{ "--frames", "same", "--out", "same" })));
    var writer = std.Io.Writer.Allocating.init(a);
    var stream = frames.Stream{ .writer = &writer.writer, .remaining = 1 };
    var round = try stream.start(42, 123);
    const page = try Node.parse(a,
        \\{"active":true,"tick":124,"events":[{"kind":"frame","tick":124,"round":42,"frame":1,"lives":12,"cash":5,"shield":0,
        \\ "shots":[],"bloons":[{"hp":1,"distance":5},{"hp":0,"distance":99},{"hp":2.5,"distance":11}]}]}
    );
    try round.page(a, page, 1);
    try std.testing.expectEqual(2, round.survivors.count);
    try std.testing.expectEqual(3.5, round.survivors.hp);
    try std.testing.expectEqual(11, round.survivors.furthest);
    try std.testing.expectError(error.RecordingBudgetExhausted, round.requestSize(50));
    stream.remaining = 20;
    try std.testing.expectError(error.ClockFailure, round.page(a, page, 1));
    round.tick = round.origin + 999_999;
    try std.testing.expectEqual(1, try round.requestSize(50));
    round.tick += 1;
    try std.testing.expectError(error.RoundTickCeiling, round.requestSize(50));
    try std.testing.expect(channel.hostError("Native tick 42 aborted. Check the game log.") == error.HostException);
    try std.testing.expect(channel.hostError("Native simulation clock failed to advance") == error.ClockFailure);
}

// Stand in for HeadlessHost.Poll in an isolated directory. Both modes must
// send the same requests, including after a short page and a readiness wait.
fn privateState(a: std.mem.Allocator, tick: u32, placed: bool, active: bool) !Node {
    var towers = out.array(a);
    if (placed) try out.add(a, &towers, .{ .id = 71, .tower = "Psi" });
    return out.node(a, .{
        .phase = "playing",
        .tick = tick,
        .round = if (tick == 6) @as(u32, 4) else 3,
        .endRound = 4,
        .active = active,
        .frame = if (active) tick else 0,
        .availableCash = 1000,
        .cashSpent = 42,
        .lives = 100,
        .shield = 0,
        .towers = towers,
        .abilities = .{.{ .id = 88, .usable = tick >= 3 }},
    });
}

fn fakeMailbox(dir: std.Io.Dir) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = common.Context{ .a = a, .io = std.testing.io, .w = undefined, .env = undefined };
    const script = try Node.parse(a,
        \\[{"op":"act","action":{"op":"place","tower":"Psi","x":0,"y":1}},
        \\ {"op":"act","action":{"op":"start"}},
        \\ {"op":"trace","ticks":2},{"op":"trace","ticks":1},{"op":"state"},
        \\ {"op":"trace","ticks":1},{"op":"state"},
        \\ {"op":"act","action":{"op":"ability","id":88,"target":71}},
        \\ {"op":"trace","ticks":2},{"op":"state"},
        \\ {"op":"act","action":{"op":"level","id":71}},
        \\ {"op":"trace","ticks":1},{"op":"state"}]
    );
    var tick: u32 = 0;
    var active = false;
    for (try script.list(), 0..) |expected, seq| {
        const deadline = c.now() + 5 * std.time.ns_per_s;
        while (!try c.exists(dir, "request.json")) {
            if (c.now() > deadline) return error.MissingPrivateCommand;
            try c.wait(1);
        }
        var request = try c.json(dir, "request.json", 4096);
        try std.testing.expectEqual(seq, try request.read(usize, "seq"));
        try std.testing.expect(request.get("session").is("test"));
        const token = try request.str("token");
        for ([_]common.Text{ "schema", "session", "seq", "token" }) |field| out.remove(&request, field);
        try common.check("private request", request, expected);
        var result: Node = undefined;
        if (request.get("op").is("trace")) {
            try std.testing.expect(active);
            var events = out.array(a);
            const count = if (tick == 0) 1 else try request.read(u32, "ticks");
            for (0..count) |_| {
                tick += 1;
                active = tick < 6;
                const kind: common.Text = if (active) "frame" else "end";
                try out.add(a, &events, .{ .tick = tick, .frame = tick, .round = 3, .kind = kind, .lives = 100, .cash = 1000, .shield = 0, .bloons = out.array(a), .shots = out.array(a) });
            }
            result = try out.node(a, .{ .events = events, .tick = tick, .active = active });
        } else {
            if (request.get("action").get("op").is("start")) active = true;
            result = try privateState(a, tick, true, active);
        }
        const reply = .{ .session = "test", .next = seq + 1, .token = token, .result = result.v };
        try dir.writeFile(c.io, .{ .sub_path = "response.json", .data = try std.json.Stringify.valueAlloc(a, reply, .{}) });
        try dir.writeFile(c.io, .{ .sub_path = "host.json", .data = try std.json.Stringify.valueAlloc(a, .{ .session = "test", .next = seq + 1 }, .{}) });
        try dir.deleteFile(c.io, "request.json");
    }
}

test "timed program and micro plans produce one identical strict stream over the private mailbox" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    const c = common.Context{ .a = a, .io = io, .w = undefined, .env = undefined };
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var capture = frames.Capture{ .file = try tmp.dir.createFileAtomic(io, "frames.jsonl", .{}) };
    defer capture.file.deinit(io);
    const program = try Node.parse(a,
        \\{"startThrough":3,"untilIdle":true,"steps":[{"op":"place","tower":"Psi","x":0,"y":1},
        \\ {"op":"ability","id":88,"target":1,"round":3,"frame":2},{"op":"level","id":1,"delay":2}]}
    );
    const plan = try commands.Plan.parse(a, try Node.parse(a,
        \\[{"op":"place","tower":"Psi","x":0,"y":1},{"op":"start"},
        \\ {"op":"ability","id":88,"target":71,"round":3,"frame":2},{"op":"level","id":71,"delay":2}]
    ), 3);
    const host = "{\"session\":\"test\",\"next\":0}";
    for ([_]rounds.Input{ .{ .program = program }, .{ .micro = plan } }) |input| {
        try tmp.dir.writeFile(io, .{ .sub_path = "host.json", .data = host });
        var ch = channel.Channel{ .dir = tmp.dir, .host = try Node.parse(a, host) };
        var s = Session{ .c = c, .channel = &ch, .snapshot = .{}, .meta = .{}, .state = try privateState(a, 0, false, false), .record_limit = 6 };
        defer s.deinit();
        var task = try std.Io.concurrent(io, fakeMailbox, .{tmp.dir});
        defer task.cancel(io) catch {};
        const result = try rounds.run(&s, input, &capture);
        try task.await(io);
        const actions = if (input == .program) try (try result.items("steps"))[1].items("during") else (try result.items("submitted"))[2..];
        try std.testing.expectEqual(2, actions.len);
        try std.testing.expectEqual(3, try actions[0].read(u32, "tick"));
        try std.testing.expectEqual(5, try actions[1].read(u32, "tick"));
        try std.testing.expectEqual(6, try s.tick());
        try std.testing.expect(!try s.running());
    }
    try std.testing.expectEqual(1, capture.totals.rounds);
    try std.testing.expectEqual(5, capture.totals.sampledFrames);
    try capture.file.link(io);
    const bytes = try tmp.dir.readFileAlloc(io, "frames.jsonl", a, .limited(4096));
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    for (0..7) |tick| {
        const event = try Node.parse(a, lines.next().?);
        try std.testing.expectEqual(tick, try event.read(usize, "tick"));
        try std.testing.expect(event.get("kind").is(if (tick == 0) "start" else if (tick == 6) "end" else "frame"));
    }
    try std.testing.expect(lines.next() == null);
}
