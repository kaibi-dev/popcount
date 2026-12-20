//! A fixed solo attachment. Capture and live actions use separate commands.
//! A match change, recovery, dialog or unconfirmed action ends the workflow.
const std = @import("std");
const common = @import("common.zig");
const commands = @import("commands.zig");
const out = common.out;
const Context = common.Context;
const Node = common.Node;
const Text = common.Text;
const eq = common.eq;
const Pipe = @import("pipe.zig").Pipe;
const audit = @import("audit.zig");

fn control(s: Node) !bool {
    return s.get("phase").is("playing") and !(try s.read(bool, "terminal")) and
        !(try s.read(bool, "paused")) and !(try s.read(bool, "popup")) and s.get("menu").is("") and
        !(try s.read(bool, "autoStart")) and s.has("micro") and !s.get("micro").is("armed");
}
fn idle(s: Node) !bool {
    return try control(s) and !(try s.read(bool, "active"));
}
// Apopalypse starts round 1 the instant its intro banner is dismissed, so the
// intro banner itself is the only pre-round idle moment for read-only capture.
fn apopalypseIntro(s: Node) bool {
    return s.get("mode").is("Apopalypse") and s.get("controls").get("dialog").get("title").is("Apopalypse");
}
fn captureIdle(s: Node) !bool {
    return s.get("phase").is("playing") and !(try s.read(bool, "terminal")) and
        !(try s.read(bool, "paused")) and (!(try s.read(bool, "popup")) or apopalypseIntro(s)) and
        s.get("menu").is("") and !(try s.read(bool, "autoStart")) and
        s.has("micro") and !s.get("micro").is("armed") and !(try s.read(bool, "active"));
}
fn solo(s: Node) !void {
    if (!try s.read(bool, "inMatch") or !s.get("match").nonempty() or try s.read(bool, "coop")) return error.ExpectedSolo;
}
fn same(a: Node, b: Node, fields: []const Text) !void {
    for (fields) |key| if (!a.has(key) or !b.has(key) or !common.equal(a.get(key), b.get(key))) return error.AttachmentChanged;
}

pub fn confirmed(before: Node, after: Node, action: Node) !bool {
    const op = try action.read(commands.Op, "op");
    if (op == .start) return try after.read(bool, "terminal") or (try idle(after) and try after.read(u32, "round") == try before.read(u32, "round") +| 1);
    const old = before.get("towers");
    const next = after.get("towers");
    if (op == .place) {
        for (try next.list()) |v| {
            if (try common.id(old, try v.read(u32, "id")) != null or
                !common.equal(v.get("tower"), action.get("tower")) or !common.equal(v.get("owner"), before.get("player"))) continue;
            if (@abs(try v.read(f64, "x") - try action.read(f64, "x")) < 0.01 and @abs(try v.read(f64, "y") - try action.read(f64, "y")) < 0.01) return true;
        }
        return false;
    }
    const key = try action.read(u32, "id");
    const a = try common.id(old, key) orelse return false;
    if (!common.equal(a.get("owner"), before.get("player"))) return false;
    const b = try common.id(next, key) orelse return op == .sell;
    if (!common.equal(b.get("owner"), a.get("owner"))) return false;
    return switch (op) {
        .target => blk: {
            const targets = try a.items("targets");
            if (targets.len < 2) return false;
            for (targets, 0..) |item, i| {
                if (!common.equal(item, a.get("target"))) continue;
                const offset = if (try action.flag("previous")) targets.len - 1 else 1;
                break :blk common.equal(targets[(i + offset) % targets.len], b.get("target"));
            }
            break :blk false;
        },
        .level => try a.get("hero").read(u32, "level") +| 1 == try b.get("hero").read(u32, "level"),
        .upgrade => blk: {
            const p = try action.read(u32, "path");
            break :blk try (try a.get("tiers").at(p)).number(u32) +| 1 == try (try b.get("tiers").at(p)).number(u32);
        },
        else => false,
    };
}

pub const Options = struct {
    patch: Text = "",
    source: Text = "",
    revision: Text = "",
    tool: ?Text = null,
    output: ?Text = null,
    rounds: u32 = 3,
    towers: std.ArrayList(Text) = .empty,
    all: bool = false,
    details: bool = false,
    actions: ?Text = null,
    micro: ?Text = null,
    cancel: ?Text = null,
    status: bool = false,
    allow: bool = false,

    fn parse(c: Context, args: []const Text, live: bool) !Options {
        var v = Options{};
        var it = common.Args{ .list = args };
        const Flag = enum { tool, out, patch, revision, source, placements, @"all-placements", details, rounds, actions, micro, status, cancel, @"allow-actions" };
        while (it.next()) |key| {
            if (!std.mem.startsWith(u8, key, "--")) return error.InvalidArguments;
            const flag = std.meta.stringToEnum(Flag, key[2..]) orelse return error.InvalidArguments;
            switch (flag) {
                .placements, .@"all-placements", .details, .rounds => if (live) return error.InvalidArguments,
                .actions, .micro, .status, .cancel, .@"allow-actions" => if (!live) return error.InvalidArguments,
                else => {},
            }
            switch (flag) {
                .tool => v.tool = try it.value(),
                .out => v.output = try it.value(),
                .patch => v.patch = try it.value(),
                .revision => v.revision = try it.value(),
                .source => v.source = try it.value(),
                .placements => try v.towers.append(c.a, try it.value()),
                .@"all-placements" => v.all = true,
                .details => v.details = true,
                .rounds => v.rounds = try std.fmt.parseInt(u32, try it.value(), 10),
                .actions => v.actions = try it.value(),
                .micro => v.micro = try it.value(),
                .status => v.status = true,
                .cancel => v.cancel = try it.value(),
                .@"allow-actions" => v.allow = true,
            }
        }
        if (live) {
            var count: usize = 0;
            for ([_]bool{ v.actions != null, v.micro != null, v.status, v.cancel != null }) |yes| count += @intFromBool(yes);
            if (count != 1) return error.ExpectedOneOperation;
            if (!v.status and !v.allow) return error.LiveActionsRequireExplicitOptIn;
        }
        if (!live or v.actions != null) {
            if (v.output == null or v.patch.len == 0 or v.revision.len == 0 or std.meta.stringToEnum(enum { base, maplist, custom }, v.source) == null) return error.ExpectedCaptureMetadata;
        }
        if (v.rounds == 0 or v.rounds > 1000 or (v.all and v.towers.items.len != 0)) return error.InvalidArguments;
        if (v.output) |path| try c.checkNew(path);
        return v;
    }
};

fn metadata(c: Context, v: Options, s: Node) !Node {
    var meta = try common.subset(c.a, s, &.{ "map", "difficulty", "mode", "hero" });
    try out.extend(c.a, &meta, .{ .backend = "bloons-agent", .patch = v.patch, .patchSource = "operator", .mod = try s.str("version"), .source = v.source, .revision = v.revision, .customMapCode = s.get("customMapCode") });
    return meta;
}

fn request(c: Context, channel: anytype, s: Node, fields: anytype) !Node {
    var q = try out.node(c.a, fields);
    try out.put(c.a, &q, "match", try s.str("match"));
    return channel.call(c, q);
}
fn attach(c: Context, channel: anytype) !Node {
    const s = try channel.call(c, try out.node(c.a, .{ .op = "state", .compact = false }));
    try solo(s);
    return s;
}
fn poll(c: Context, channel: anytype, last: Node) !Node {
    const s = try request(c, channel, last, .{ .op = "state", .compact = false });
    try solo(s);
    try same(last, s, &.{ "match", "recoveries", "version", "map", "difficulty", "mode", "hero", "player" });
    if (!common.equal(s.get("customMapCode"), last.get("customMapCode"))) return error.AttachmentChanged;
    return s;
}
fn boundary(c: Context, channel: anytype, last: Node) !Node {
    const s = try poll(c, channel, last);
    if (!try idle(s)) return error.NotIdle;
    try same(last, s, &.{ "seq", "round", "lives", "shield", "availableCash", "towers", "abilities", "fast", "startRound", "endRound" });
    return s;
}
fn placements(c: Context, channel: anytype, s: Node, grids: *Node, name: Text, points: Node) !void {
    if (grids.has(name)) return error.DuplicateTower;
    const reply = try request(c, channel, s, .{ .op = "placements", .tower = name, .points = points });
    if (!reply.get("BaseId").is(name)) return error.UnexpectedPlacementTower;
    const rows = try reply.items("points");
    const expected = try points.list();
    if (rows.len != expected.len) return error.IncompleteGrid;
    for (rows, expected) |p, q| {
        try same(q, p, &.{ "x", "y" });
        _ = try p.read(bool, "valid");
    }
    try out.put(c.a, grids, name, reply.get("points"));
}

fn captureBoundary(c: Context, channel: anytype, last: Node) !Node {
    const s = try poll(c, channel, last);
    if (!try captureIdle(s)) return error.NotIdle;
    try same(last, s, &.{ "seq", "round", "lives", "shield", "availableCash", "towers", "abilities", "fast", "startRound", "endRound" });
    return s;
}
pub fn capture(c: Context, channel: anytype, v: Options) !Node {
    const initial = try attach(c, channel);
    if (!try captureIdle(initial)) return error.NotIdle;
    const s = try captureBoundary(c, channel, initial);
    const layout = try request(c, channel, s, .{ .op = "map", .areas = true, .stride = 1 });
    if (!layout.get("map").is(try s.str("map"))) return error.UnexpectedMap;
    const shop = try request(c, channel, s, .{ .op = "shop" });
    _ = try shop.list();
    var preview = out.array(c.a);
    var start = try s.read(u32, "round");
    const end = @min(try s.read(u32, "endRound"), start +| (v.rounds - 1));
    if (start == 0 or end < start) return error.InvalidRoundPage;
    while (start <= end) {
        const count = @min(20, end - start + 1);
        const rows = try (try request(c, channel, s, .{ .op = "rounds", .start = start, .count = count })).list();
        if (rows.len > count) return error.InvalidRoundPage;
        for (rows, 0..) |r, i| {
            if (try r.read(u32, "round") != start + i) return error.InvalidRoundPage;
            try out.add(c.a, &preview, r);
        }
        if (rows.len < count or count > end - start) break;
        start += count;
    }
    const state = try common.subset(c.a, s, &.{ "round", "tick", "frame", "lives", "shield", "availableCash", "towers", "abilities", "player", "startRound", "endRound", "fast" });
    var result = try out.node(c.a, .{ .schema = 1, .meta = try metadata(c, v, s), .geometryHash = try common.digest(c.a, layout), .geometry = layout, .state = state, .shop = shop, .rounds = preview });
    if (v.all or v.towers.items.len != 0) {
        const points = try common.grid(c.a);
        var grids = out.object();
        if (v.all) {
            for (try shop.list()) |row| if (try row.read(bool, "available")) try placements(c, channel, s, &grids, try row.str("tower"), points);
        } else for (v.towers.items) |name| try placements(c, channel, s, &grids, name, points);
        try out.put(c.a, &result, "placements", grids);
    }
    if (v.details) {
        var details = out.array(c.a);
        for (try s.items("towers")) |t| {
            const detail = try request(c, channel, s, .{ .op = "tower_detail", .id = try t.read(u32, "id") });
            try same(t, detail.get("stats"), &.{ "id", "tower", "model", "owner", "tiers", "x", "y" });
            try out.add(c.a, &details, detail);
        }
        try out.put(c.a, &result, "towerDetails", details);
    }
    _ = try captureBoundary(c, channel, s);
    return result;
}

fn step(c: Context, channel: anytype, last: Node, action: Node) !Node {
    const before = try boundary(c, channel, last);
    const op = try action.str("op");
    const deadline = c.now() + 90 * std.time.ns_per_s;
    var q = try out.copy(c.a, action);
    try out.put(c.a, &q, "match", try last.str("match"));
    const receipt = try channel.call(c, q);
    if (!receipt.get("submitted").is(op) or !common.equal(receipt.get("match"), last.get("match"))) return error.UnexpectedAcknowledgement;
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    var temp = c;
    temp.a = scratch.allocator();
    while (c.now() < deadline) {
        _ = scratch.reset(.retain_capacity);
        const after = try poll(temp, channel, before);
        if (try after.read(bool, "terminal")) {
            if (!eq(op, "start") or !(after.get("phase").is("defeat") or after.get("phase").is("victory"))) return error.UnexpectedTerminal;
        } else if (!try control(after) or (!eq(op, "start") and (try after.read(bool, "active") or !common.equal(before.get("round"), after.get("round"))))) return error.ControlStateChanged;
        if (try confirmed(before, after, action)) return c.clone(after);
        try c.wait(100);
    }
    return error.UnconfirmedAction;
}

pub fn controlMatch(c: Context, channel: anytype, v: Options) !Node {
    const actions = if (v.actions) |path| try commands.sequence(c.a, try c.file(path), true) else null;
    var last = try attach(c, channel);
    if (v.status) {
        const status = try request(c, channel, last, .{ .op = "micro_status" });
        try same(last, status, &.{"match"});
        return status;
    }
    if (!v.allow) return error.LiveActionsRequireExplicitOptIn;
    if (v.cancel) |id| {
        const status = try request(c, channel, last, .{ .op = "micro_cancel", .id = id });
        try same(last, status, &.{"match"});
        if (!status.get("id").is(id) or status.get("status").is("armed")) return error.UnexpectedAcknowledgement;
        return status;
    }
    if (!try idle(last)) return error.NotIdle;
    if (v.micro) |path| {
        const plan = try commands.Plan.parse(c.a, try c.file(path), try last.read(u32, "round"));
        for (plan.steps) |order| switch (try order.action.read(commands.Op, "op")) {
            .paragon, .merge, .pet, .power, .link, .ambush => return error.UnexpectedAction,
            else => {},
        };
        _ = try boundary(c, channel, last);
        const receipt = try request(c, channel, last, .{ .op = "micro", .steps = plan.commands });
        try same(last, receipt, &.{"match"});
        if ((try receipt.str("id")).len == 0 or !receipt.get("status").is("armed") or
            try receipt.read(u32, "index") != 0 or try receipt.read(u32, "total") != plan.steps.len or
            !common.equal(receipt.get("next"), try plan.commands.at(0))) return error.UnexpectedAcknowledgement;
        return receipt;
    }
    var trace = try out.node(c.a, .{ .schema = 1, .meta = try metadata(c, v, last), .initial = try common.summary(c.a, last), .steps = out.array(c.a) });
    for (actions orelse return error.ExpectedActions, 0..) |action, i| {
        errdefer std.log.err("Live decision {d} stopped. Inspect the game before continuing", .{i});
        last = try step(c, channel, last, action);
        try out.append(c.a, &trace, "steps", .{ .action = action, .after = try common.summary(c.a, last) });
        if (try last.read(bool, "terminal")) break;
    }
    return trace;
}

pub fn run(c: Context, args: []const Text, live: bool) !void {
    const options = try Options.parse(c, args, live);
    if (options.tool != null or live and options.allow) try audit.check(c, options.tool, false);
    const result = if (live) try controlMatch(c, Pipe{}, options) else try capture(c, Pipe{}, options);
    if (options.output) |path| {
        try c.save(path, result);
        try c.line(.{ .file = path, .decisions = (try result.items("steps")).len, .rounds = (try result.items("rounds")).len });
    } else try c.line(result);
}
