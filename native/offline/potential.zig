//! Structural damage coverage. A hit here is possible with an unmodified
//! profile, unlimited range and no time pressure. This is not a prediction
//! that the defenses will win a wave.
const std = @import("std");
const sim = @import("../sim/match.zig");
const graph = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");

pub fn canHit(d: *const graph.Definition, profile: u32, layer: u32, submerged: ?bool) bool {
    for (d.profiles[profile].weapons) |w| {
        const attack = &d.setup.attacks[w.attack];
        if (submerged != null and attack.has(.submerged) and attack.get(.submerged) != submerged) continue;
        if (hits(d, w.attack, layer, 0)) return true;
    }
    return false;
}

fn hits(d: *const graph.Definition, id: u32, index: u32, depth: u32) bool {
    if (id == model.none or depth > 32) return false;
    const a = &d.setup.attacks[id];
    if (hits(d, a.value(.alternate), index, depth + 1) or hits(d, a.value(.paired), index, depth + 1)) return true;
    const layer = &d.setup.layers[index];
    if ((layer.camo and !(a.camo and a.sees_camo)) or layer.properties & a.immune != 0) return false;
    if (!a.filter.matches(layer, index, layer.tags, layer.properties) or
        !a.collision.matches(layer, index, layer.tags, layer.properties)) return false;
    if (@import("../combat/eval.zig").directDamage(a, layer, index) > 0) return true;
    for (a.triggers) |t| if (hits(d, t.child, index, depth + 1)) return true;
    return false;
}

const Name = []const u8;
fn less(_: void, x: Name, y: Name) bool {
    return std.mem.lessThan(u8, x, y);
}

const Counts = struct {
    const Entry = struct { name: Name, value: usize };
    entries: std.ArrayList(Entry) = .empty,

    fn add(c: *Counts, a: std.mem.Allocator, name: Name, value: usize) !void {
        var i: usize = 0;
        while (i < c.entries.items.len) : (i += 1) {
            const e = &c.entries.items[i];
            switch (std.mem.order(u8, name, e.name)) {
                .lt => break,
                .eq => {
                    e.value += value;
                    return;
                },
                .gt => {},
            }
        }
        try c.entries.insert(a, i, .{ .name = name, .value = value });
    }

    pub fn jsonStringify(c: Counts, w: *std.json.Stringify) !void {
        try w.beginObject();
        for (c.entries.items) |entry| {
            try w.objectField(entry.name);
            try w.write(entry.value);
        }
        try w.endObject();
    }
};

pub fn coverage(m: *sim.Match) ![]const u8 {
    _ = m.output.reset(.retain_capacity);
    const a = m.output.allocator();
    const d = m.data();
    var bases: std.ArrayList(Name) = .empty;
    var queue: std.ArrayList(u32) = .empty;
    for (d.shop, m.stock, m.catalog.grid) |shop, stock, grid| {
        if (!shop.available or stock.remaining == 0) continue;
        for (grid) |site| {
            if (site.valid) break;
        } else continue;
        try bases.append(a, d.profiles[shop.base].name);
        try queue.append(a, shop.base);
    }
    for (m.towers.items) |t| try queue.append(a, t.profile);

    const available = try a.alloc(bool, d.profiles.len);
    @memset(available, false);
    var reachable: usize = 0;
    var partial: usize = 0;
    var missing: Counts = .{};
    while (queue.pop()) |id| {
        if (available[id]) continue;
        available[id] = true;
        reachable += 1;
        const p = &d.profiles[id];
        partial += @intFromBool(p.remaining.len > 0);
        for (p.remaining) |key| try missing.add(a, key, 1);
        if (p.hero) |h| if (h.form) |form| try queue.append(a, form);
        if (d.shop[p.shop].paragon) |q| if (q.from(@intCast(id))) try queue.append(a, q.next);
        for (p.upgrades) |edge| try queue.append(a, edge.next);
    }
    var disconnected: std.ArrayList(Name) = .empty;
    try disconnected.appendSlice(a, d.disconnected);
    for (d.profiles, available) |p, ok| if (!ok) try disconnected.append(a, p.name);
    @import("../core/stable_sort.zig").sort(Name, disconnected.items, {}, less);
    const seen = try a.alloc(bool, d.info.len);
    @memset(seen, false);
    var checked: usize = 0;
    var gaps: Counts = .{};
    for (d.rounds, 0..) |round, i| {
        for (round.groups) |g| if (g.count != 0) try queue.append(a, g.layer);
        while (queue.pop()) |index| {
            if (seen[index]) continue;
            checked += 1;
            seen[index] = true;
            try queue.appendSlice(a, d.setup.layers[index].children);
            for (available, 0..) |ok, id| {
                if (ok and canHit(d, @intCast(id), index, null)) break;
            } else try gaps.add(a, d.info[index].name, d.start + i);
        }
    }
    return std.json.Stringify.valueAlloc(a, .{
        .shop = bases.items,
        .towerModels = d.profiles.len + d.disconnected.len,
        .reachableModels = reachable,
        .profilesWithUnmodeledBehaviors = partial,
        .unmodeledBehaviors = missing,
        .disconnectedModels = disconnected.items,
        .excludedTowers = d.excluded,
        .layers = checked,
        .firstRoundWithoutDirectDamage = gaps,
    }, .{});
}
