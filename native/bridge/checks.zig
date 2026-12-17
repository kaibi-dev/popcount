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
