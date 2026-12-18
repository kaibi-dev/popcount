//! Link power stock to hidden tower families and shared projectile profiles.
const inventory = @import("../catalog/types/power_inventory.zig");
const Node = @import("json.zig").Node;
const Builder = @import("attacks.zig").Builder;

pub fn load(b: *Builder, meta: Node, m: Node) ![]const inventory.Spec {
    const entries = try m.items("powers");
    const grants = try meta.items("powers");
    if (entries.len != grants.len or entries.len > inventory.limit) return error.InvalidPowerGrant;
    if (entries.len == 0) return &.{};
    const specs = try b.a.alloc(inventory.Spec, entries.len);
    for (entries, grants, specs) |entry, grant, *s| {
        const g = try grant.decode(b.a, inventory.Grant);
        if (!entry.get("kind").is(@tagName(g.kind)) or g.count != try entry.read(u32, "count")) return error.InvalidPowerGrant;
        s.* = try entry.record(b.a, inventory.Spec, .{
            .shop = if (g.kind.tower()) b.shop.family(@tagName(g.kind)) else null,
            .attack = if (g.kind.track()) try b.register(entry.get("shot"), .payload) else if (g.kind == .SuperMonkeyStorm) try b.periodic(try entry.read(u32, "amount"), 0, true, &.{}) else null,
        });
    }
    return specs;
}
