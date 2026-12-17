const spec = @import("../powers/items.zig");
const terrain = @import("terrain.zig");
const Node = @import("json.zig").Node;
const Builder = @import("attacks.zig").Builder;

fn bonus(b: *Builder, comptime key: []const u8, amount: f32) !@import("../catalog/model.zig").Modifier {
    var ids: @import("std").ArrayList(u32) = .empty;
    for (b.layers.layers, 0..) |*l, i| if (@field(l, key)) try ids.append(b.a, @intCast(i));
    return .{ .tags = 0, .every = false, .invert = false, .multiplier = 1, .add = amount, .uncapped = false, .by_id = ids.items, .exact = true };
}

pub fn load(b: *Builder, r: Node) !spec.Shop {
    const a = b.a;
    const rows = try r.items("items");
    if (rows.len != spec.count) return error.InvalidInventory;
    const items = try a.alloc(spec.Item, rows.len);
    for (rows, items) |row, *item| {
        const raw = try row.items("versions");
        const versions = try a.alloc(spec.Version, raw.len);
        for (raw, versions) |v, *version| {
            const unit = v.get("unit");
            version.* = try v.record(a, spec.Version, .{
                .unit = if (unit.exists()) try @import("units.zig").unit(b, unit) else null,
                .attack = try b.register(v.get("shot"), .payload),
            });
        }
        item.* = try row.record(a, spec.Item, .{ .versions = versions });
    }
    const rule = terrain.SiteRule{ .name = "GeraldoItem", .radius = 3, .category = 16, .types = &.{ "land", "shallowWater" } };
    return r.record(a, spec.Shop, .{ .items = items, .camo = try bonus(b, "camo", try r.get("potion").read(f32, "bonusCamoDamage")), .fort = [2]@import("../catalog/model.zig").Modifier{
        try bonus(b, "fortified", try r.get("pickles").read(f32, "bonusFortDamage")),
        try bonus(b, "fortified", try r.get("pickles").read(f32, "bonusFortDamageV2")),
    }, .surfaces = try b.scene.surfaces(a, &.{rule}) });
}
