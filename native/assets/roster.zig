//! A portable action mask from a matching pair of companion exports. The
//! model compiler still derives costs, stats and upgrade edges from GameModel.
const std = @import("std");
const out = @import("output.zig");
const src = @import("source.zig");
const digest = @import("../ingest/digest.zig").digest;
const Text = src.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

pub const Roster = struct {
    towers: Node = .{},
    upgrades: Node = .{},
    hash: Text = "all-base",

    pub fn load(a: Allocator, row: Node) !Roster {
        if (!row.exists()) return .{};
        if (try row.read(u32, "schema") != 1 or !row.get("patch").is(src.build)) return error.IncompatibleRoster;
        for ([_]Text{ "towers", "upgrades" }) |key| {
            const entries = try row.need(key);
            if (!entries.nonempty()) return error.EmptyRoster;
            for (try entries.keys()) |name| {
                if (name.len == 0) return error.InvalidRoster;
                _ = try entries.read(bool, name);
            }
        }
        return .{ .towers = row.get("towers"), .upgrades = row.get("upgrades"), .hash = try digest(a, row) };
    }

    pub fn restrict(r: Roster, a: Allocator, shop: *Node) !void {
        if (!r.towers.exists()) return;
        for (shop.v.array.items) |*item| {
            var row = Node{ .v = item.* };
            const name = try row.str("tower");
            if (try row.flag("available") and !try r.towers.value(bool, name, false)) {
                try out.put(a, &row, "available", false);
                item.* = row.v;
            }
        }
    }

    pub fn unlocked(r: Roster, name: Text) !bool {
        if (!r.upgrades.exists()) return true;
        return r.upgrades.value(bool, name, false);
    }
};

pub fn capture(a: Allocator, snapshot: Node, models: Node) !Node {
    const meta = try snapshot.need("meta");
    if (try snapshot.read(u32, "schema") != 1 or !meta.get("backend").is("bloons-agent") or
        !meta.get("patch").is(src.build) or try models.read(u32, "schema") != 1 or
        !models.get("version").is(src.version)) return error.IncompatibleObserver;
    if (!models.has("errors") or (try models.items("errors")).len != 0) return error.IncompleteObserver;
    for ([_]Text{ "map", "mode", "difficulty" }) |key| if (!models.get(key).is(try meta.str(key))) return error.MismatchedBinding;
    if (!snapshot.get("geometryHash").is(try digest(a, try snapshot.need("geometry")))) return error.MismatchedBinding;
    var towers = out.object();
    for (try snapshot.items("shop")) |item| {
        const name = try item.str("tower");
        if (towers.has(name)) return error.DuplicateTower;
        try out.put(a, &towers, name, try item.read(bool, "available"));
    }
    var upgrades = out.object();
    for (try models.items("towers")) |tower| {
        for (try tower.items("upgrades")) |edge| {
            const name = try edge.str("upgrade");
            const unlocked = try edge.read(bool, "unlocked");
            if (upgrades.has(name) and try upgrades.flag(name) != unlocked) return error.ConflictingUnlocks;
            try out.put(a, &upgrades, name, unlocked);
        }
    }
    const result = try out.node(a, .{ .schema = 1, .patch = src.build, .towers = towers, .upgrades = upgrades });
    _ = try Roster.load(a, result);
    return result;
}
