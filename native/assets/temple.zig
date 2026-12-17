//! Keep the group's price bounds and order until the actual sacrifice.
//! Attack and support payloads use the same converters as regular towers.
const std = @import("std");
const out = @import("output.zig");
const src = @import("source.zig");
const Record = @import("graph.zig").Record;
const Compiler = @import("compiler.zig").Compiler;
const Text = out.Text;
const Node = out.Node;

const modifiers = [_][3]Text{
    .{ "DamageTowerMutatorModel", "damage", "damage" },
    .{ "PierceTowerMutatorModel", "pierce", "pierce" },
    .{ "ReloadTimeTowerMutatorModel", "rate", "multiplier" },
    .{ "RangeTowerMutatorModel", "range", "rangeIncrease" },
    .{ "ProjectileSizeTowerMutatorModel", "size", "sizeModifier" },
    .{ "ProjectileSpeedTowerMutatorModel", "speed", "speedModifier" },
    .{ "WindChanceTowerMutatorModel", "wind", "windChance" },
};

pub fn describe(c: *const Compiler, t: Record, b: Record, profile: Node) !Node {
    const a = c.a;
    var parent = try out.copy(a, profile);
    var features = try out.copy(a, parent.get("traits"));
    try out.put(a, &features, "temple", true);
    try out.put(a, &parent, "traits", features);
    var result = out.array(a);
    var list = try t.list();
    while (try list.next()) |group| {
        if (!src.has(group.kind(), "TempleTowerMutatorGroup")) continue;
        var it = try group.children("mutators");
        while (try it.next()) |q| {
            const gate = try q.child("conditionalId");
            var rule = try out.node(a, .{
                .id = q.value("mutationId"),
                .category = group.value("towerSet"),
                .minimum = group.value("cost"),
                .maximum = if (gate) |v| v.value("cost") else null,
            });
            if (q.is("AddAttackTowerMutatorModel")) {
                const attack = try c.attack(try q.require("attackModel"), false);
                for (try attack.items("weapons")) |w| {
                    var row = try out.copy(a, rule);
                    if (w.get("carrier").nonempty()) {
                        try out.extend(a, &row, .{ .kind = "carrier", .value = w.get("carrier") });
                    } else {
                        try out.extend(a, &row, .{
                            .kind = "attack",
                            .value = try @import("resolve.zig").weapon(a, parent, attack, w),
                            .inherit = try w.get("weaponBehaviors").hasString("UseParentEjectModel"),
                            .local = try attack.get("behaviors").hasString("UseTowerRangeModel"),
                        });
                    }
                    try out.add(a, &result, row);
                }
                continue;
            }
            if (q.is("AddBehaviorToTowerMutatorModel")) {
                const extra = try @import("traits.zig").describe(c, t, try q.list());
                if (extra.remaining.len != 0) return error.UnsupportedSacrifice;
                try out.extend(a, &rule, .{ .kind = "support", .value = extra.traits });
            } else {
                for (modifiers) |m| {
                    if (!q.is(m[0])) continue;
                    try out.extend(a, &rule, .{ .kind = m[1], .value = q.value(m[2]) });
                    break;
                } else return error.UnsupportedSacrifice;
            }
            try out.add(a, &result, rule);
        }
    }
    return out.node(a, .{
        .name = b.value("templeId"),
        .delay = try b.frames("weaponDelay"),
        .count = b.value("towerGroupCount"),
        .tcboo = b.value("checkForThereCanOnlyBeOne"),
        // CanFire compares transformationWeaponDelay directly to elapsed.
        .transformation = @as(u32, @intFromFloat(@ceil(try b.number("transformationWeaponDelay")))),
        .rules = result,
    });
}
