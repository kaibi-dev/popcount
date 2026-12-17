//! Optional local adapters. The simulator has no dependency on this executable.
const std = @import("std");
const common = @import("bridge/common.zig");
const usage =
    \\popcount-tools audit [--tool DIR]            check MicroStep and list the MCP signatures
    \\popcount-tools state                         read the current agent state, including menus
    \\popcount-tools capture --patch BUILD --source base|maplist|custom --revision ID --out FILE
    \\                  [--rounds N] [--details] [--placements TOWER]... [--all-placements]
    \\popcount-tools bind-map SCENE CAPTURE STEPS [--out FILE]
    \\popcount-tools live --status|--cancel ID|--micro FILE|--actions FILE [--allow-actions]
    \\                  [--tool DIR] [--patch BUILD --source NAME --revision ID --out FILE]
    \\popcount-tools headless --session DIR --snapshot FILE [--seed INT] [--out FILE] [--verify]
    \\                  [--actions FILE | --micro FILE | --replay FILE | --plan |
    \\                   --program FILE [--probe FILE] [--profile] [--batch 1..4096]
    \\                     [--frames NEW.jsonl [--page 1..1024] [--record-limit TICKS]] |
    \\                   --compare FILE --frames EXISTING.jsonl [--changes FILE]]
    \\popcount-tools symbols [--namespace NAME] [--dump DIR] [--game DIR] [--out FILE]
    \\popcount-tools parity LEDGER.json [CACHE_ROOT]
    \\popcount-tools decompile [--namespace NAME] [--out DIR] [--show|--list|--annotate|--prepare|--usage]
    \\                  [--dump DIR] [--game DIR] [--ghidra DIR] [--java DIR] NAME...|--all
    \\popcount-tools view CATALOG [TRACE] [--port N | --out FILE]
    \\
;
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    var buf: [64 * 1024]u8 = undefined;
    var output: std.Io.File.Writer = .init(.stdout(), init.io, &buf);
    const c = common.Context{ .a = a, .io = init.io, .w = &output.interface, .env = init.environ_map };
    defer c.w.flush() catch {};
    if (args.len == 1 or common.eq(args[1], "--help")) return c.w.writeAll(usage);
    const command = std.meta.stringToEnum(enum { audit, state, @"bind-map", capture, live, headless, symbols, decompile, parity, view }, args[1]) orelse return error.UnknownCommand;
    switch (command) {
        .state => {
            if (args.len != 2) return error.InvalidArguments;
            const channel = @import("bridge/pipe.zig").Pipe{};
            try c.line(try channel.call(c, try common.out.node(a, .{ .op = "state", .compact = false })));
        },
        .@"bind-map" => try @import("bridge/binding.zig").run(c, args[2..]),
        .live, .capture => try @import("bridge/live.zig").run(c, args[2..], command == .live),
        .decompile => try @import("bridge/decompile.zig").run(c, args[2..]),
        .parity => try @import("bridge/parity.zig").run(c, args[2..]),
        .symbols => try @import("bridge/symbols.zig").run(c, args[2..]),
        .headless => try @import("bridge/headless.zig").run(c, args[2..]),
        .view => try @import("bridge/view.zig").run(c, args[2..]),
        .audit => try @import("bridge/audit.zig").run(c, args[2..]),
    }
    try c.w.flush();
}

test {
    _ = @import("core/probe.zig");
    _ = @import("ingest/impact.zig");
    _ = @import("offline/round_program.zig");
    _ = @import("sim/behavior_test.zig");
    _ = @import("replay/evidence.zig");
    _ = @import("economy/economy.zig");
    _ = @import("combat/damage.zig");
    _ = @import("towers/variants.zig");
    _ = @import("towers/weapon.zig");
    _ = @import("towers/deployment.zig");
    _ = @import("bloons/status.zig");
    _ = @import("combat/grid.zig");
    _ = @import("combat/flight.zig");
    _ = @import("bridge/binding.zig");
    _ = @import("bridge/view.zig");
    _ = @import("bridge/checks.zig");
    _ = @import("bridge/private_frames.zig");
    _ = @import("bridge/parity.zig");
}
