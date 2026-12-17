//! Resolve the installed map list, solo mutators, round sets and script IDs.
//! Keep scene data in a separate arena so a batch can reuse the global tables.
const std = @import("std");
const src = @import("source.zig");
const bin = @import("serialized.zig");
const json = @import("../ingest/json.zig");
const Node = json.Node;
const Text = src.Text;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Variant = @import("variants.zig").Definition;

pub const Mutation = struct { kind: Text, data: Node };
pub const Map = struct { name: Text, difficulty: i32, water: bool };
pub const RoundSet = struct {
    rows: []const Node,
    scale: f32,
    thresholds: []const Node,
    final: f32,

    pub fn income(r: RoundSet, n: u32) !f32 {
        if (n == 0) return error.InvalidRound;
        for (r.thresholds) |rule| {
            if (n - 1 < try rule.read(u32, "threshold")) return rule.read(f32, "multiplier");
        }
        return r.final;
    }
};

pub fn truth(row: Node, key: Text) !bool {
    const value = row.get(key).v;
    return switch (value) {
        .integer => |i| i != 0,
        .bool => |b| b,
        .null => false,
        else => error.InvalidFlag,
    };
}
pub fn id(ref: Node) !i64 {
    return ref.read(i64, "m_PathID");
}

const Objects = std.AutoHashMapUnmanaged(i64, Node);

pub const Game = struct {
    variants: []const Variant = &.{},
    components: std.AutoHashMapUnmanaged(i64, Text) = .empty,
    maps: []const Map = &.{},
    mods: std.StringHashMapUnmanaged([]const Mutation) = .empty,
    rounds: std.StringHashMapUnmanaged(RoundSet) = .empty,
    scripts: std.AutoHashMapUnmanaged(i64, Text) = .empty,

    pub fn map(g: *const Game, name: Text) !Map {
        for (g.maps) |m| if (src.eq(name, m.name)) return m;
        return error.UnknownMap;
    }

    pub fn load(a: Allocator, io: Io, game: Io.Dir) !Game {
        const folder = try game.openDir(io, src.bundles, .{ .iterate = true });
        defer folder.close(io);
        var g = Game{};
        const game_raw = try src.bundle(folder, io, a, "game_data_assets_all_", src.game_data_hash);
        var records: Objects = .empty;
        var variants: std.ArrayList(Variant) = .empty;
        var data = Node{};
        for (try bin.bundle.files(a, game_raw)) |item| {
            const f = try bin.File.read(a, item.data);
            for (f.objects) |o| {
                if (o.class() == 114 and o.has("bloonVariantModel")) {
                    const row = Node{ .v = try f.decode(a, o) };
                    try variants.append(a, try Variant.read(a, f, row));
                    continue;
                }
                if (o.class() != 114 or !(o.has("mapSet") or o.has("Maps") or o.has("rounds") or o.has("thresholds") or o.has("mutatorMods"))) continue;
                const row = Node{ .v = try f.decode(a, o) };
                if (row.get("m_Name").is("GameData")) data = row;
                try records.put(a, o.path, row);
            }
        }
        g.variants = variants.items;
        const map_set = records.get(try id(data.get("mapSet"))) orelse return error.MissingMapSet;
        const list = try map_set.get("Maps").items("items");
        const maps = try a.alloc(Map, list.len);
        for (maps, list) |*m, r| m.* = .{ .name = try r.str("id"), .difficulty = try r.read(i32, "difficulty"), .water = try truth(r, "hasWater") };
        g.maps = maps;
        var it = records.valueIterator();
        while (it.next()) |r| {
            if (r.has("mutatorMods") and r.has("references")) {
                var refs: Objects = .empty;
                for (try r.get("references").items("RefIds")) |entry| try refs.put(a, try entry.read(i64, "rid"), entry);
                const raw = try r.items("mutatorMods");
                const operations = try a.alloc(Mutation, raw.len);
                for (raw, operations) |ref, *q| {
                    const entry = refs.get(try ref.read(i64, "rid")) orelse return error.MissingMutation;
                    q.* = .{ .kind = try entry.get("type").str("class"), .data = try entry.need("data") };
                }
                try g.mods.put(a, try r.str("m_Name"), operations);
            }
            if (r.has("rounds") and r.has("linkedIncomeSet")) {
                const income = records.get(try id(r.get("linkedIncomeSet"))) orelse continue;
                try g.rounds.put(a, try r.str("m_Name"), .{
                    .rows = try r.items("rounds"),
                    .scale = try r.read(f32, "scale"),
                    .thresholds = try income.get("thresholds").items("items"),
                    .final = try income.read(f32, "finalMultiplier"),
                });
            }
        }
        const scripts_raw = try src.bundle(folder, io, a, "*_monoscripts_", src.scripts_hash);
        for (try bin.bundle.files(a, scripts_raw)) |item| {
            const f = try bin.File.read(a, item.data);
            for (f.objects) |o| {
                if (o.class() != 115) continue;
                const r = Node{ .v = try f.decode(a, o) };
                const namespace = try r.str("m_Namespace");
                if (src.has(namespace, "Assets.Scripts.")) try g.components.put(a, o.path, try r.str("m_ClassName"));
                if (!src.has(namespace, "Assets.Scripts.Unity.Map")) continue;
                try g.scripts.put(a, o.path, try r.str("m_ClassName"));
            }
        }
        return g;
    }
};

pub const Scene = struct {
    shared: Objects = .empty,
    shared_classes: std.AutoHashMapUnmanaged(i64, Text) = .empty,
    components: std.AutoHashMapUnmanaged(i64, Text) = .empty,
    objects: Objects = .empty,
    scripts: std.AutoHashMapUnmanaged(i64, Text) = .empty,
    root: i64 = 0,
    sha256: [64]u8,

    pub fn get(s: *const Scene, key: i64) !Node {
        return s.objects.get(key) orelse error.UnknownSceneObject;
    }
    pub fn kind(s: *const Scene, key: i64) Text {
        return s.scripts.get(key) orelse "";
    }
    pub fn load(a: Allocator, io: Io, game: Io.Dir, data: *const Game, name: Text) !Scene {
        _ = try data.map(name);
        const slug = try std.ascii.allocLowerString(a, name);
        for (slug) |*v| if (v.* == '#') {
            v.* = '-';
        };
        const prefix = try std.fmt.allocPrint(a, "map_{s}_scenes_all_", .{slug});
        const folder = try game.openDir(io, src.bundles, .{ .iterate = true });
        defer folder.close(io);
        const raw = try src.bundle(folder, io, a, prefix, null);
        var s = Scene{ .sha256 = src.sha256(raw) };
        for (try bin.bundle.files(a, raw)) |item| {
            const f = try bin.File.read(a, item.data);
            for (f.objects) |o| {
                switch (o.class()) {
                    1, 4, 114, 224 => {},
                    else => continue,
                }
                const r = Node{ .v = try f.decode(a, o) };
                // A scene's serialized object keys and the local .sharedAssets
                // keys overlap. A PPtr file index selects the namespace.
                if (src.ends(item.name, ".sharedAssets")) {
                    if (r.has("m_Script")) {
                        const script = try id(r.get("m_Script"));
                        if (data.components.get(script)) |k| try s.shared_classes.put(a, o.path, k);
                    }
                    try s.shared.put(a, o.path, r);
                    continue;
                }
                try s.objects.put(a, o.path, r);
                if (r.has("m_Script")) {
                    const script = try id(r.get("m_Script"));
                    if (data.components.get(script)) |name_of_component| try s.components.put(a, o.path, name_of_component);
                    const class = data.scripts.get(script) orelse continue;
                    try s.scripts.put(a, o.path, class);
                    if (src.eq(class, "Map")) {
                        if (s.root != 0) return error.MultipleMapRoots;
                        s.root = o.path;
                    }
                }
            }
        }
        if (s.root == 0) return error.MissingMap;
        return s;
    }
};
