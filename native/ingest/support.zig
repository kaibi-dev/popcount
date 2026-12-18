//! Stack keys are independent between range, discount and economy systems.
//! This keeps textual names out of the inner loops for support resolution.
const std = @import("std");
const support = @import("../catalog/types/support.zig");
const commerce = @import("../catalog/types/income.zig").Commerce;
const json = @import("json.zig");
const Node = json.Node;
const Text = json.Text;
const fx = @import("effects.zig");
const Builder = @import("attacks.zig").Builder;
const kind = enum { buff, zone, discount, stack, cashback };

// SlowBloonsZone.BloonEnter (10c0f80) applies a named mutation.
// Compile BAD immunity into the same tag test as explicit filters.
pub fn zoneExclusions(layers: *@import("layers.zig").Table, q: Node) !u64 {
    var exclude = try layers.mask(q.get("exclude"));
    if (!try q.flag("grow") and @import("../catalog/types/status.zig").badRejects(try q.str("name"))) {
        exclude |= try layers.tag("Bad");
    }
    return exclude;
}

pub const Groups = struct {
    tables: [5]std.StringHashMapUnmanaged(u8) = @splat(.empty),

    fn group(g: *Groups, b: *Builder, k: kind, r: Node) !u8 {
        const table = &g.tables[@backingInt(k)];
        const key = try r.str(if (k == .cashback) "group" else "name");
        if (table.get(key)) |id| return id;
        // Reserve the high zone bit for the matching active Eclipse mutators.
        if (table.count() >= @as(usize, if (k == .zone) 63 else 64)) return error.TooManySupportGroups;
        const id: u8 = @intCast(table.count());
        try table.put(b.a, key, id);
        return id;
    }
    pub fn buffs(g: *Groups, b: *Builder, t: Node) !support.Config {
        var cfg = support.Config{};
        try t.assign(b.a, &cfg, .{
            .category = "category",
            .ice = "ice",
            .pool = "pool",
            .height = "height",
            .water = "water",
            .amphibious = "amphibious",
            .cash = "cashBoost",
            .opening = "openingRate",
            .submerge = "submerge",
            .nautical = "nautical",
            .obyn = "obyn",
            .zombies = "zombies",
            .resistance = "resistance",
            .water_height = "waterHeight",
            .grave = "grave",
            .detect_camo = "detectCamo",
        });
        var list: std.ArrayList(support.Buff) = .empty;
        cfg.aim_totem = t.get("totem").get("kind").is("totem");
        for ([_]Node{ t, t.get("totem") }, 0..) |source, i| {
            for (try source.items("buffs")) |r| {
                var ids = b.shop.all();
                if (try r.flag("water")) ids &= @import("terrain.zig").aquatic(b.shop.rules, try r.flag("exclusive"));
                for (try r.items("bases")) |set| ids &= try b.shop.mask(set);
                try list.append(b.a, try r.record(b.a, support.Buff, .{
                    .group = try g.group(b, .buff, r),
                    .mutation = support.Mutation.classify(try r.str("name")),
                    .unique = try r.value(bool, "unique", try r.value(u32, "stacks", 1) == 1),
                    .bases = ids,
                    .totem = i == 1,
                    .requires_totem = i == 1 and cfg.aim_totem,
                    .modifier = if (r.get("modifier").exists()) try fx.modifier(b.layers, r.get("modifier")) else null,
                }));
            }
        }
        cfg.buffs = list.items;
        const areas = try t.items("zones");
        const zones = try b.a.alloc(support.Zone, areas.len);
        for (zones, areas) |*out, q| out.* = try q.record(b.a, support.Zone, .{
            .group = try g.group(b, .zone, q),
            .include = try b.layers.mask(q.get("include")),
            .exclude = try zoneExclusions(b.layers, q),
        });
        cfg.zones = zones;
        const dc = try t.items("discounts");
        const discounts = try b.a.alloc(support.Discount, dc.len);
        for (dc, discounts) |q, *out| out.* = try q.record(b.a, support.Discount, .{
            .group = try g.group(b, .discount, q),
            .own = try q.read(bool, "self"),
            .targets = if (q.get("targets").nonempty()) try b.shop.mask(q.get("targets")) else b.shop.all(),
        });
        cfg.discounts = discounts;
        const winter = t.get("winter");
        if (winter.exists()) {
            const frost = @import("../catalog/types/weapons.zig").Frost;
            var w = try winter.record(b.a, frost.Winter, .{
                .ice = b.shop.family("IceMonkey"),
                .xp = null,
                .fragments = &.{},
            });
            const xp = winter.get("xp");
            if (xp.exists()) w.xp = try xp.record(b.a, @typeInfo(@FieldType(frost.Winter, "xp")).optional.child, .{ .towers = try b.shop.mask(xp.get("towers")) });
            const shard = winter.get("fragments");
            if (shard.exists()) {
                const items = try b.a.alloc(frost.Fragments, 1);
                items[0] = try shard.record(b.a, frost.Fragments, .{ .attack = try b.register(try shard.need("shot"), .payload) });
                w.fragments = items;
            }
            cfg.winter = w;
        }
        const workshop = t.get("workshop");
        if (workshop.exists()) {
            const Workshop = @import("../catalog/types/aircraft.zig").Jet.Workshop;
            const rows = try workshop.items("rules");
            const rules = try b.a.alloc(Workshop.Rule, rows.len);
            for (rules, rows) |*rule, row| rule.* = try row.record(b.a, Workshop.Rule, .{ .bases = try b.shop.mask(row.get("bases")) });
            cfg.workshop = try workshop.record(b.a, Workshop, .{
                .bases = try b.shop.mask(workshop.get("bases")),
                .rules = rules,
            });
        }
        const links = t.get("radiusLinks");
        if (links.exists()) {
            const slots = try links.keys();
            const pairs = try b.a.alloc(support.Link, slots.len);
            for (pairs, slots) |*out, key| {
                const part = key[0 .. std.mem.indexOfScalar(u8, key, '.') orelse key.len];
                out.* = .{ .slot = try std.fmt.parseInt(u32, part, 10), .paired = std.mem.endsWith(u8, key, ".paired"), .offset = try links.read(f32, key) };
            }
            cfg.links = pairs;
        }
        const stack = t.get("stack");
        if (stack.exists()) cfg.stack = try stack.record(b.a, support.Stack, .{ .group = try g.group(b, .stack, stack), .targets = try b.shop.mask(stack.get("ids")) });
        const allies = t.get("allies");
        if (allies.exists()) cfg.allies = try allies.record(b.a, support.Allies, .{ .targets = try b.shop.mask(allies.get("ids")) });
        inline for (.{ "absorption", "opolis", "city" }, .{ "absorb", "opolis", "city" }, .{ support.Absorb, support.Opolis, support.City }) |src, field, T| {
            const row = t.get(src);
            if (row.exists()) @field(cfg, field) = try row.record(b.a, T, .{ .shop = b.shop.family(try row.str("tower")) });
        }
        return cfg;
    }

    pub fn trade(g: *Groups, b: *Builder, t: Node) !commerce.Config {
        var cfg = commerce.Config{};
        try t.assign(b.a, &cfg, .{ .sell = "sell", .merchant = "merchant", .market = "market", .flagship = "flagship", .naval_paragon = "navalParagon", .naval = "naval" });
        inline for (.{ "cashback", "additional" }) |field| {
            const zone = t.get(field);
            if (zone.exists()) @field(cfg, field) = try zone.record(b.a, commerce.Cashback, .{
                .group = try g.group(b, .cashback, zone),
                .targets = if (zone.get("targets").nonempty()) try b.shop.mask(zone.get("targets")) else b.shop.all(),
            });
        }
        const empire = t.get("empire");
        if (empire.exists()) {
            var mods: [2]@import("../catalog/model.zig").Modifier = undefined;
            for (&mods, [_]Text{ "ceramic", "moab" }, [_]Text{ "Ceramic", "Moabs" }) |*mod, key, tag| {
                mod.* = .{ .tags = try b.layers.tag(tag), .every = false, .invert = false, .uncapped = false, .multiplier = 1, .add = try empire.read(f32, key) };
            }
            cfg.empire = try empire.record(b.a, commerce.Empire, .{ .modifiers = mods });
        }
        return cfg;
    }
};
