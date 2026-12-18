//! Assign shop and profile indices once, preserving the export's upgrade
//! traversal order. Validate even islands that are absent from the shop.
const std = @import("std");
const catalog = @import("../catalog/catalog.zig");
const terrain = @import("terrain.zig");
const json = @import("json.zig");
const Text = json.Text;
const Node = json.Node;
const Allocator = std.mem.Allocator;
const none = catalog.none;
const less = @import("digest.zig").less;

const Item = struct { key: Text, family: u32 };

pub const Index = struct {
    a: Allocator,
    rows: Node,
    items: []const Node,
    shop: []catalog.Shop,
    rules: []terrain.SiteRule,
    profiles: []const Item,
    by_family: std.StringHashMapUnmanaged(u32) = .empty,
    by_model: std.StringHashMapUnmanaged(u32) = .empty,
    disconnected: []const Text = &.{},
    excluded: []const Text = &.{},

    pub fn family(index: *const Index, key: Text) u32 {
        return index.by_family.get(key) orelse none;
    }
    pub fn find(index: *const Index, key: Text) !u32 {
        return index.by_model.get(key) orelse error.UnknownTowerProfile;
    }
    pub fn all(index: *const Index) u64 {
        return if (index.shop.len == 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(index.shop.len)) - 1;
    }
    pub fn mask(index: *const Index, names: Node) !u64 {
        var result: u64 = 0;
        for (try names.list()) |n| {
            const i = index.family(try n.string());
            if (i != none) result |= @as(u64, 1) << @intCast(i);
        }
        return result;
    }
    pub fn upgrades(index: *const Index, row: Node) ![]const catalog.Upgrade {
        const input = try row.items("upgrades");
        const out = try index.a.alloc(catalog.Upgrade, input.len);
        for (input, out) |q, *u| {
            const cost = try q.read(f32, "cost");
            u.* = .{ .path = try q.read(u32, "path"), .cost = cost, .base = try q.value(f32, "baseCost", cost), .next = try index.find(try q.str("model")) };
        }
        return out;
    }
    pub fn discounts(index: *const Index, m: Node) ![]const catalog.Discount {
        const input = try m.items("discounts");
        const out = try index.a.alloc(catalog.Discount, input.len);
        for (input, out) |q, *u| u.* = .{ .targets = try index.mask(q.get("towers")), .charges = try q.read(i32, "charges"), .multiplier = try q.read(f32, "multiplier"), .subtraction = try q.read(f32, "subtraction") };
        return out;
    }
    pub fn initial(index: *const Index, state: Node, m: Node) ![]const catalog.Initial {
        const input = try state.items("towers");
        const out = try index.a.alloc(catalog.Initial, input.len);
        for (input, out) |t, *q| {
            if (try t.read(i64, "owner") != try state.read(i64, "player") or try t.flag("stunned")) return error.UnsupportedInitialTower;
            const id = try t.read(u32, "id");
            q.* = .{
                .id = id,
                .profile = try index.find(try t.str("model")),
                .xp = try t.get("hero").value(f32, "relativeXp", 0),
                .pos = try json.point(t),
                .tiers = try t.get("tiers").decode(index.a, [3]u32),
                .target = try t.read(?@import("../catalog/model.zig").Target, "target"),
                .worth = try t.read(f32, "worth"),
                .bank = try t.value(f32, "bank", 0),
                .damage = try t.read(u64, "damageDealt"),
                .pops = try t.read(u64, "pops"),
                .earned = try t.value(f64, "cashEarned", 0),
                .ready = try m.get("readyIn").read(u32, try json.decimal(index.a, id)),
                .can_sell = try t.read(bool, "canSell"),
            };
        }
        return out;
    }

    fn assign(index: *Index, s: Node, m: Node) !void {
        var profiles: std.ArrayList(Item) = .empty;
        var stack: std.ArrayList(Text) = .empty;
        for (index.items, index.shop, index.rules, 0..) |q, *entry, *r, i| {
            const name = try q.str("tower");
            const key = try q.str("model");
            try stack.append(index.a, key);
            while (stack.pop()) |item| {
                const slot = try index.by_model.getOrPut(index.a, item);
                if (slot.found_existing) {
                    if (profiles.items[slot.value_ptr.*].family != i) return error.AmbiguousFamily;
                    continue;
                }
                slot.value_ptr.* = @intCast(profiles.items.len);
                try profiles.append(index.a, .{ .key = item, .family = @intCast(i) });
                const form = index.rows.get(item).get("traits").get("form");
                if (form.exists()) try stack.append(index.a, try form.string());
                for (try index.rows.get(item).items("upgrades")) |u| try stack.append(index.a, try u.str("model"));
            }
            const price = try q.read(f32, "price");
            const specific = m.get("placements").get(name);
            const footprint: @import("../catalog/types/placement.zig").Shape = if (m.has("terrain")) try specific.get("footprint").decode(index.a, @import("../catalog/types/placement.zig").Shape) else .{ .radius = try q.read(f32, "radius") };
            r.* = .{ .name = name, .radius = footprint.radius, .category = try specific.value(u32, "category", 0), .types = try specific.get("types").strings(index.a) };
            const rows = try s.get("placements").items(name);
            const sites = try index.a.alloc(@import("../catalog/types/placement.zig").Site, rows.len);
            for (rows, sites) |site, *p| p.* = .{ .pos = try json.point(site), .valid = try site.read(bool, "valid") };
            const exclusive = m.get("free").get(name).get("exclusive");
            entry.* = .{
                .name = name,
                .base = try index.find(key),
                .price = price,
                .paid = try m.get("basePrices").value(f32, name, try m.get("paidPrices").value(f32, name, price)),
                .available = try q.read(bool, "available"),
                .remaining = try q.read(?u32, "remaining"),
                .free = try q.read(u32, "free"),
                .exclusive = if (exclusive.exists()) index.family(try exclusive.string()) else none,
                .shape = footprint,
                .sites = sites,
                .category = r.category,
                .land = r.has("land"),
                .water = r.has("water"),
            };
        }
        for (try s.get("geometry").items("restrictions")) |rule| {
            if (!rule.has("maxCountModifier")) continue;
            const id = index.family(try rule.str("towerBaseId"));
            if (id == none) continue;
            const path = try rule.read(u32, "path");
            if (path >= 3 or try rule.read(u32, "tier") != 5) return error.InvalidTierRestriction;
            const count = &index.shop[id].fifth[path];
            count.* = try std.math.add(u32, count.*, try rule.read(u32, "maxCountModifier"));
        }
        // Append special upgrades after the regular graph so ordinary IDs
        // stay stable across hero choices and optional paragon support.
        for (index.shop, 0..) |*entry, i| {
            const q = index.rows.get(profiles.items[entry.base].key).get("paragonUpgrade");
            if (!q.exists()) continue;
            const name = try q.str("model");
            if (!index.rows.has(name) or !index.rows.get(name).get("traits").has("paragonDelay") or index.by_model.contains(name)) return error.InvalidParagon;
            const raw = try q.items("sources");
            const sources = try index.a.alloc(u32, raw.len);
            for (raw, sources) |r, *v| v.* = try index.find(try r.string());
            const target: u32 = @intCast(profiles.items.len);
            try index.by_model.put(index.a, name, target);
            try profiles.append(index.a, .{ .key = name, .family = @intCast(i) });
            entry.paragon = .{ .next = target, .cost = try q.read(f32, "cost"), .sources = sources };
        }
        index.profiles = profiles.items;
    }
};

fn validate(a: Allocator, rows: Node) !void {
    const keys = try rows.keys();
    if (keys.len > 100000) return error.TooManyProfiles;
    const indegree = try a.alloc(u32, keys.len);
    @memset(indegree, 0);
    for (keys) |key| {
        const row = try rows.need(key);
        var seen: [3]bool = @splat(false);
        for (try row.items("upgrades")) |u| {
            const path = try u.read(u32, "path");
            if (path >= 3 or seen[path] or try u.read(f32, "cost") < 0) return error.InvalidOffer;
            seen[path] = true;
            const next = rows.v.object.getIndex(try u.str("model")) orelse return error.MissingUpgrade;
            indegree[next] += 1;
        }
    }
    var stack: std.ArrayList(usize) = .empty;
    for (indegree, 0..) |degree, i| if (degree == 0) {
        try stack.append(a, i);
    };
    var count: usize = 0;
    while (stack.pop()) |i| {
        count += 1;
        for (try rows.get(keys[i]).items("upgrades")) |u| {
            const next = rows.v.object.getIndex(try u.str("model")).?;
            indegree[next] -= 1;
            if (indegree[next] == 0) try stack.append(a, next);
        }
    }
    if (count != keys.len) return error.CyclicUpgrade;
}

pub fn load(a: Allocator, s: Node, m: Node) !Index {
    const rows = try m.need("towers");
    try validate(a, rows);
    var index = Index{ .a = a, .rows = rows, .items = &.{}, .shop = &.{}, .rules = &.{}, .profiles = &.{} };
    var items: std.ArrayList(Node) = .empty;
    for (try s.items("shop")) |q| {
        if (!rows.has(try q.str("model"))) continue;
        const name = try q.str("tower");
        if (index.by_family.contains(name)) return error.DuplicateShopEntry;
        if (items.items.len >= 64) return error.ShopLimit;
        try index.by_family.put(a, name, @intCast(items.items.len));
        try items.append(a, q);
    }
    index.items = items.items;
    index.rules = try a.alloc(terrain.SiteRule, items.items.len);
    index.shop = try a.alloc(catalog.Shop, items.items.len);
    try index.assign(s, m);
    var disconnected: std.ArrayList(Text) = .empty;
    for (try rows.keys()) |k| if (!index.by_model.contains(k)) {
        try disconnected.append(a, k);
    };
    for (try m.items("unresolved")) |gap| try disconnected.append(a, try gap.str("name"));
    std.mem.sortUnstable(Text, disconnected.items, {}, less);
    index.disconnected = disconnected.items;
    const excluded = try m.items("excludedTowers");
    const names = try a.alloc(Text, excluded.len);
    for (excluded, names) |q, *n| n.* = try q.string();
    std.mem.sortUnstable(Text, names, {}, less);
    index.excluded = names;
    return index;
}
