//! Materialize the closure of the selected rounds under splitting,
//! regrowing and cleansing. Repeated children each contribute leak damage.
const std = @import("std");
const graph = @import("graph.zig");
const variants = @import("variants.zig");
const out = @import("output.zig");
const Rules = @import("rules.zig").Rules;
const Text = out.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

const Source = union(enum) {
    base: struct { index: graph.Index, rules: *const Rules, defs: []const variants.Definition },
    observer: struct { rows: Node, speed: f32 },

    fn contains(s: *const Source, name: Text) !bool {
        return switch (s.*) {
            .base => |*b| try variants.Match.resolve(&b.index, b.defs, name) != null,
            .observer => |r| r.rows.has(name),
        };
    }

    fn describe(s: *const Source, a: Allocator, name: Text) !Node {
        switch (s.*) {
            .base => |*base| {
                const match = try variants.Match.resolve(&base.index, base.defs, name) orelse return error.UnknownLayer;
                var row = try describeBase(a, match.base.name(), match.base, base.rules);
                if (match.variant) |d| try d.apply(a, &base.index, match.base, name, &row);
                return row;
            },
            .observer => |o| {
                if (!o.rows.has(name)) return error.UnknownLayer;
                var row = try out.copy(a, o.rows.get(name));
                if (!row.has("cash")) try out.put(a, &row, "cash", 1);
                try out.put(a, &row, "speedFrames", try row.read(f32, "speedFrames") * o.speed);
                return row;
            },
        }
    }
};

fn describeBase(a: Allocator, name: Text, b: graph.Record, rules: *const Rules) !Node {
    const grow = try b.behavior("GrowModel");
    const tags = try b.values("tags");
    const hp = try rules.maxHp(b, tags);
    const speed = rules.speed(try b.number("speed"));
    var circles = out.array(a);
    if (try b.child("collisionGroup")) |body| {
        var it = try body.children("collisionGroup");
        while (try it.next()) |c| try out.add(a, &circles, try out.fields(a, c, &.{ "offset", "radius" }));
    }
    var cash = out.integral(0);
    var bonus = out.integral(0);
    if (try b.behavior("DistributeCashModel")) |reward| {
        if (!try reward.flag("giveNoCash")) {
            const value = try reward.number("cash");
            cash = try out.node(a, (value + try reward.number("additive")) * try reward.number("multiplier") + try reward.number("additionalCash"));
            for (tags) |tag| if (tag.is("Ceramic")) {
                bonus = try out.node(a, value * 86);
                break;
            };
        }
    }
    var children = Node{};
    if (try b.behavior("SpawnChildrenModel")) |split| children = try out.node(a, try split.values("children"));
    var row = try out.fields(a, b, &.{ "id", "baseId", "layerNumber", "legendsType", "radius", "danger", "leakDamageSet", "leakDamageMultiplier", "isGrow", "isFortified", "isCamo", "isMoab", "isBoss", "isInvulnerable", "distributeDamageToChildren", "isImmuneToSlow", "isFixedMaxHealth" });
    try out.extend(a, &row, .{
        .name = name,
        .speed = speed,
        .speedFrames = speed * @as(f32, 1.0 / 60.0),
        .maxHealth = hp,
        .leakDamage = b.value("leakDamage"),
        .properties = b.value("bloonProperties"),
        .tags = tags,
        .cash = cash,
        .circles = circles,
        .collisionGroupId = if (try b.child("collisionGroup")) |group| try group.value("collisionGroup").index() else @as(u32, 0),
        .ceramicBonus = bonus,
        .children = children,
        .growRate = if (grow) |q| q.value("rate") else null,
        .growTo = if (grow) |q| q.value("growToId") else null,
        .overrideChild = if (grow) |q| q.value("overrideChildWithColor") else null,
        .behaviors = try out.kinds(a, b, "behaviors"),
    });
    if (try b.contains("tags", "Boss")) try out.put(a, &row, "encounter", try @import("../boss/project.zig").describe(a, b));
    return row;
}

const Layers = struct {
    a: Allocator,
    source: Source,
    result: Node,
    visiting: std.StringHashMapUnmanaged(void) = .empty,

    fn visit(l: *Layers, name: Text) anyerror!f32 {
        if (l.result.has(name)) return l.result.get(name).read(f32, "leakDamage");
        const a = l.a;
        if (l.visiting.count() >= 256) return error.SplitDepthExceeded;
        if ((try l.visiting.getOrPut(a, name)).found_existing) return error.CyclicSplit;
        defer _ = l.visiting.remove(name);
        var row = try l.source.describe(a, name);
        var leak = try row.read(f32, "leakDamage");
        for (try row.items("children")) |child| leak += try l.visit(try child.string());
        const fixed = try row.read(f32, "leakDamageSet");
        if (fixed != 0) leak = fixed;
        leak *= try row.read(f32, "leakDamageMultiplier");
        try out.extend(a, &row, .{
            .hp = try row.need("maxHealth"),
            .leakPart = row.get("leakDamage"),
            .leakDamage = leak,
        });
        try out.put(a, &l.result, name, row);
        return leak;
    }
    fn queue(l: *const Layers, more: *std.ArrayList(Text), name: Text) !void {
        if (!l.result.has(name) and try l.source.contains(name)) try more.append(l.a, name);
    }
};

pub fn load(a: Allocator, g: *const graph.Graph, rules: *const Rules, rounds: Node, freeplay: Node, defs: []const variants.Definition) !Node {
    return loadWithBosses(a, g, rules, rounds, freeplay, defs, &.{});
}

pub fn loadWithBosses(a: Allocator, g: *const graph.Graph, rules: *const Rules, rounds: Node, freeplay: Node, defs: []const variants.Definition, bosses: []const Text) !Node {
    // Short previews can omit the layer a tower transforms targets into,
    // or the reference layer that sets Vigilante's leak threshold.
    var extra: std.StringHashMapUnmanaged(void) = .empty;
    for (bosses) |name| try extra.put(a, name, {});
    for (g.nodes, 0..) |slot, i| {
        if (slot.kind != .record) continue;
        const q = graph.Record{ .graph = g, .id = @intCast(i) };
        const name = if (q.is("VigilanteTowerBehaviorModel")) q.value("oneHealthHighestBloon") else if (q.is("MorphBloonModel")) q.value("bloonId") else continue;
        if (name.truth()) try extra.put(a, try name.text(), {});
    }
    return collect(a, .{ .base = .{ .index = try graph.Index.init(a, g, "bloons"), .rules = rules, .defs = defs } }, rounds, freeplay, &extra);
}

pub fn capture(a: Allocator, runtime: Node, rounds: Node) !Node {
    var rows = out.object();
    for (try runtime.items("layers")) |row| {
        const id = try row.str("name");
        if (rows.has(id)) return error.DuplicateLayer;
        try out.put(a, &rows, id, row);
    }
    return collect(a, .{ .observer = .{ .rows = rows, .speed = try runtime.read(f32, "mapWideBloonSpeed") } }, rounds, .{}, &.empty);
}

fn collect(a: Allocator, source: Source, rounds: Node, freeplay: Node, extra: *const std.StringHashMapUnmanaged(void)) !Node {
    var l = Layers{ .a = a, .source = source, .result = out.object() };
    var names: std.ArrayList(Text) = .empty;
    var roots = extra.keyIterator();
    while (roots.next()) |key| try names.append(a, key.*);
    for (try rounds.list()) |round| for (try round.items("groups")) |q| {
        if (try q.read(u32, "count") > 0) try names.append(a, try q.str("bloon"));
    };
    for (try freeplay.items("entries")) |q| try names.append(a, try q.str("bloon"));
    var start: usize = 0;
    var phayze = false;
    while (names.items.len != 0) {
        std.mem.sortUnstable(Text, names.items, {}, @import("../ingest/digest.zig").less);
        for (names.items) |name| _ = try l.visit(name);
        names.clearRetainingCapacity();
        const keys = try l.result.keys();
        if (!phayze) {
            for (keys[start..]) |key| if (l.result.get(key).get("encounter").get("kind").is("Phayze")) {
                phayze = true;
                start = 0;
                break;
            };
        }
        for (keys[start..]) |key| {
            const encounter = l.result.get(key).get("encounter");
            // ThrowBloonsAction tests model.id + "Camo" on the current
            // layer. Include only the variants that actually exist.
            if (phayze and !encounter.exists() and !std.mem.endsWith(u8, key, "Camo"))
                try l.queue(&names, try std.mem.concat(a, u8, &.{ key, "Camo" }));
            if (encounter.exists()) {
                for (try encounter.items("spawns")) |spawn| {
                    for (try spawn.items("layers")) |child| try l.queue(&names, try child.string());
                }
                const behavior = encounter.get("behavior");
                for ([_]Text{ "head", "body", "tail", "tombstone", "rocks" }) |field| {
                    const ref = behavior.get(field);
                    if (ref.exists()) try l.queue(&names, try ref.string());
                }
            }
            const grow = l.result.get(key).get("growTo");
            if (grow.exists()) try l.queue(&names, try grow.string());
            const revive = l.result.get(key).get("reviveAs");
            if (revive.exists()) try l.queue(&names, try revive.string());
            for ([_]Text{ "Camo", "Regrow", "Fortified" }) |modifier| {
                if (std.mem.indexOf(u8, key, modifier) != null) try l.queue(&names, try std.mem.replaceOwned(u8, a, key, modifier, ""));
            }
        }
        start = keys.len;
    }
    return l.result;
}
