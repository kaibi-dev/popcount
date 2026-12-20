//! Index model names and tags once. Compute subtree totals in a stable,
//! child-first order so a missing edge or a split cycle fails the import.
const std = @import("std");
const json = @import("json.zig");
const model = @import("../catalog/model.zig");
const schedule = @import("../catalog/types/schedule.zig");
const Allocator = std.mem.Allocator;
const Text = json.Text;
const Node = json.Node;
const less = @import("digest.zig").less;

pub const Table = struct {
    a: Allocator,
    source: Node,
    info: []schedule.LayerInfo,
    layers: []model.Layer,
    encounters: std.ArrayList(@import("../boss/spec.zig").Spec) = .empty,
    order: []u32,
    tags: std.StringHashMapUnmanaged(u64) = .empty,
    collision_groups: std.AutoHashMapUnmanaged(u32, u32) = .empty,

    pub fn lookup(t: *const Table, name: Text) ?u32 {
        const id = t.source.v.object.getIndex(name) orelse return null;
        return @intCast(id);
    }
    pub fn index(t: *const Table, name: Text) !u32 {
        return t.lookup(name) orelse error.MissingLayer;
    }
    pub fn row(t: *const Table, i: usize) Node {
        return .{ .v = t.source.v.object.values()[i] };
    }
    pub fn tag(t: *Table, name: Text) !u64 {
        if (t.tags.get(name)) |bit| return bit;
        if (t.tags.count() >= 64) return error.TagLimit;
        const bit = @as(u64, 1) << @intCast(t.tags.count());
        try t.tags.put(t.a, name, bit);
        return bit;
    }
    pub fn mask(t: *Table, list: Node) !u64 {
        const items = try list.list();
        if (items.len == 0) return 0;
        if (items.len == 1) return t.tag(try items[0].string());
        var bits: u64 = 0;
        var pending: std.ArrayList(Text) = .empty;
        for (items) |item| {
            const key = try item.string();
            if (t.tags.get(key)) |bit| {
                bits |= bit;
            } else try pending.append(t.a, key);
        }
        std.mem.sortUnstable(Text, pending.items, {}, less);
        for (pending.items) |key| bits |= try t.tag(key);
        return bits;
    }
    pub fn any(t: *const Table, bits: u64, names: []const Text) bool {
        for (names) |name| if (bits & (t.tags.get(name) orelse 0) != 0) return true;
        return false;
    }

    fn fill(t: *Table, i: usize, name: Text) !void {
        const r = t.row(i);
        const boss = r.get("encounter");
        if (!boss.exists() and (try r.flag("isBoss") or try r.flag("isInvulnerable"))) return error.UnsupportedLayer;
        const base = try r.value(Text, "baseId", name);
        const speed = try r.read(f32, "speed");
        const leak = try r.read(f32, "leakDamage");
        const grow = try r.value(f64, "growRate", 0);
        if (grow < 0 or grow > 1e6 or speed < 0 or (speed == 0 and !boss.exists()) or leak < 0) return error.InvalidLayer;
        const bits = try t.mask(r.get("tags"));
        const fixed = r.get("leakDamageSet");
        const ceramic = t.any(bits, &.{"Ceramic"});
        const lead = t.any(bits, &.{"Lead"});
        t.info[i] = .{
            .name = name,
            .base = base,
            .ceramic = ceramic,
            .fixed = try r.flag("isFixedMaxHealth") or t.any(bits, &.{"Boss"}),
            .fixed_leak = if (fixed.v == .bool) fixed.v.bool else (try r.value(f32, "leakDamageSet", 0)) != 0,
            .leak_part = try r.value(f32, "leakPart", leak),
            .bonus = try r.value(f32, "ceramicBonus", 0),
            .test_bloon = t.any(bits, &.{"Test"}),
        };
        const children = if (r.get("child").exists()) &[_]Node{r.get("child")} else try r.items("children");
        const ids = try t.a.alloc(u32, children.len);
        for (children, ids) |c, *id| id.* = try t.index(try c.string());
        const raw = try r.items("circles");
        const circles = try t.a.alloc([3]f32, raw.len);
        var extent = try r.read(f32, "radius");
        for (raw, circles) |c, *v| {
            const off = try json.point(c.get("offset"));
            v.* = .{ off.x, off.y, try c.read(f32, "radius") };
            extent = @max(extent, @abs(off.x) + @abs(off.y) + @abs(v[2]));
        }
        const bad = t.any(bits, &.{"Bad"});
        const exempt = t.any(bits, &.{ "Boss", "Rock", "Miniboss" });
        const to = r.get("growTo");
        const revive = r.get("reviveAs");
        const shield_hits = try r.value(u8, "shieldHits", 0);
        const revive_frames = try r.value(u16, "reviveFrames", 0);
        // Observer-only exports may have the behavior name without the
        // parameters needed to execute it. Never silently drop the effect.
        const behaviors = r.get("behaviors");
        if (try behaviors.hasString("ZombieBloonBehaviorModel") != (revive_frames > 0) or
            try behaviors.hasString("CapReceivedDamageModel") != (shield_hits > 0 or boss.has("cap"))) return error.UnsupportedLayerBehavior;
        // AdditionalCollisions returns a shared array. Resolve its asset
        // identity to one local index, even across fortified variants.
        const group = try r.value(u32, "collisionGroupId", 0);
        const axis = if (group == 0) model.none else blk: {
            const slot = try t.collision_groups.getOrPut(t.a, group);
            if (!slot.found_existing) slot.value_ptr.* = @intCast(i);
            break :blk slot.value_ptr.*;
        };
        t.layers[i] = .{
            .is_boss = try r.flag("isBoss"),
            .encounter = if (boss.exists()) try @import("../boss/compile.zig").append(t, boss) else model.none,
            .hp = try r.read(u32, "hp"),
            .cash = try r.read(f32, "cash"),
            .leak = leak,
            .danger = try r.read(f32, "danger"),
            .radius = try r.read(f32, "radius"),
            .speed = speed,
            .step = try r.value(f32, "speedFrames", speed * @as(f32, 1.0 / 60.0)),
            .properties = try r.value(u32, "properties", 0),
            .camo = try r.read(bool, "isCamo") or boss.get("kind").is("Phayze"),
            .moab = try r.flag("isMoab"),
            .number = try r.value(u32, "layerNumber", 0),
            .lead = lead,
            .rock = t.any(bits, &.{"Rock"}),
            .fortified = try r.flag("isFortified"),
            .vigilante_exempt = exempt,
            .unliftable = t.any(bits, &.{ "Golden", "Boss", "Miniboss", "Bad" }),
            .unpullable = (try r.value(i32, "legendsType", -1)) == 1 or t.any(bits, &.{ "Tombstone", "Boss" }),
            .kind = std.meta.stringToEnum(@import("../catalog/types/deployments.zig").Sentry.Kind, base) orelse .other,
            .vine_bonus = @as(f32, if (lead) 5 else 0) + @as(f32, if (ceramic) 10 else 0),
            .morphable = ids.len > 0 and !bad and !exempt,
            .slow_immune = try r.flag("isImmuneToSlow"),
            .heavy = t.any(bits, &.{ "Ceramic", "Lead", "Fortified" }),
            .bad = bad,
            .tags = bits,
            .circles = circles,
            .collision_axis = axis,
            .extent = extent + 0.001,
            .distribute = try r.value(bool, "distributeDamageToChildren", true),
            .children = ids,
            .grow_frames = @intFromFloat(@as(f32, @floatCast(grow * 60))),
            .grow_to = if (to.exists()) t.lookup(try to.string()) orelse model.none else model.none,
            .override_child = if (r.get("overrideChild").exists() and !r.get("overrideChild").is("")) std.meta.stringToEnum(@import("../catalog/types/deployments.zig").Sentry.Kind, try r.read(Text, "overrideChild")) orelse return error.UnsupportedLayerBehavior else null,
            .shield_hits = shield_hits,
            .revive_frames = revive_frames,
            .revive_as = if (revive.exists()) try t.index(try revive.string()) else model.none,
        };
    }

    fn totals(t: *Table) !void {
        const done = try t.a.alloc(bool, t.layers.len);
        @memset(done, false);
        var count: usize = 0;
        while (count < done.len) {
            const previous = count;
            next: for (t.layers, 0..) |*l, i| {
                if (done[i]) continue;
                for (l.children) |c| if (!done[c]) continue :next;
                var cash: f64 = 0;
                for (l.children) |c| {
                    const child = t.layers[c];
                    l.below = try std.math.add(u64, l.below, try std.math.add(u64, child.below, child.hp));
                    cash += child.total_cash;
                    l.total_layers = try std.math.add(u32, l.total_layers, child.total_layers);
                }
                l.total_cash = @floatCast(cash + try t.row(i).read(f64, "cash"));
                t.order[count] = @intCast(i);
                done[i] = true;
                count += 1;
            }
            if (count == previous) return error.CyclicLayer;
        }
    }
};

pub fn load(a: Allocator, source: Node) !Table {
    const names = try source.keys();
    if (names.len == 0 or names.len > 65536) return error.InvalidLayerCount;
    var t = Table{ .a = a, .source = source, .info = try a.alloc(schedule.LayerInfo, names.len), .layers = try a.alloc(model.Layer, names.len), .order = try a.alloc(u32, names.len) };
    var tags: std.StringHashMapUnmanaged(void) = .empty;
    for (names) |name| for (try source.get(name).items("tags")) |x| try tags.put(a, try x.string(), {});
    const keys = try a.alloc(Text, tags.count());
    var it = tags.keyIterator();
    for (keys) |*k| k.* = it.next().?.*;
    std.mem.sortUnstable(Text, keys, {}, less);
    for (keys) |k| _ = try t.tag(k);
    for (names, 0..) |name, i| try t.fill(i, name);
    try t.totals();
    return t;
}

pub fn freeplay(t: *const Table, m: Node, end: u32) !@import("../catalog/types/freeplay.zig").Program {
    const src = m.get("freeplay");
    if (!src.exists()) return .{};
    const play = @import("../catalog/types/freeplay.zig");
    // FreeplayBloonGroupModel.CalculateScore (13fb1d0) consults the
    // progressive model's leak totals, independently of scaled combat HP.
    const first = try src.read(u32, "first");
    const priced = if (try m.flag("progressiveDifficulty"))
        try @import("../catalog/rounds.zig").scale(t.a, t.layers, t.info, t.order, 0, first)
    else
        t.layers;
    defer if (priced.ptr != t.layers.ptr) t.a.free(priced);
    const rows = try src.items("entries");
    if (rows.len > 65535) return error.InvalidFreeplay;
    const entries = try t.a.alloc(play.Entry, rows.len);
    for (entries, rows) |*e, row| {
        const name = try row.str("bloon");
        const layer = try t.index(name);
        const count = try row.read(u32, "count");
        if (count == 0 or count > model.max_entities) return error.InvalidFreeplay;
        const g = schedule.Group{ .layer = layer, .count = count, .start = try row.read(f32, "start"), .end = try row.read(f32, "end") };
        const tags = t.source.get(name).get("tags");
        const score = try row.read(f32, "score");
        e.* = .{
            .bounds = try row.get("bounds").decode(t.a, []const [2]u32),
            .group = g,
            .score = if (score > 0) score else play.Entry.price(g, priced[layer].leak, try tags.hasString("Camo"), try tags.hasString("Grow")),
        };
    }
    const p = play.Program{ .first = first, .entries = entries };
    try p.validate(t.layers.len, end);
    return p;
}

pub fn rounds(t: *const Table, s: Node, m: Node) ![]schedule.Round {
    const start = try s.get("state").read(u32, "round");
    const end = try s.get("state").read(u32, "endRound");
    if (start == 0 or start > end or end > 1000000) return error.InvalidRound;
    const overlap = s.get("meta").get("mode").is("Apopalypse") and s.get("meta").has("probe");
    var out: std.ArrayList(schedule.Round) = .empty;
    for (try s.items("rounds")) |r| {
        const n = try r.read(u32, "round");
        if (n != start + out.items.len) return error.NonConsecutiveRound;
        if (n > end and !overlap) break;
        const key = try json.decimal(t.a, n);
        const groups = try r.items("groups");
        const rows = try t.a.alloc(schedule.Group, groups.len);
        for (groups, rows) |g, *row| {
            const name = try g.str("bloon");
            const layer = try t.index(name);
            row.* = .{ .layer = layer, .count = try g.read(u32, "count"), .start = try g.read(f32, "start"), .end = try g.read(f32, "end") };
            for (try m.items("healthOverrides")) |rule| {
                if (!rule.get("bloonId").is(name) or try rule.read(u32, "round") != n) continue;
                const hp = @as(f32, @floatFromInt(t.layers[layer].hp)) * try rule.read(f32, "healthMultiplier");
                if (hp < 1 or hp >= 4294967296.0) return error.InvalidHealth;
                row.hp = @intFromFloat(hp);
            }
        }
        try out.append(t.a, .{ .groups = rows, .reward = try m.get("roundCash").read(f64, key), .income = try m.get("popIncome").value(f32, key, 1) });
    }
    if (out.items.len == 0) return error.MissingRoundPreview;
    return out.items;
}
