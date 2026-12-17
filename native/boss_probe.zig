const std = @import("std");
const sim = @import("sim/match.zig");
const Vec = @import("core/track.zig").Vec;
const Match = sim.Match;
const check = std.testing.expect;
const fail = std.testing.expectError;
const Slot = @import("towers/abilities/casting.zig").Slot;
const out = std.debug.print;
fn act(comptime op: sim.Op, q: sim.Action) sim.Action {
    var ac = q;
    ac.op = @backingInt(op);
    return ac;
}
fn point(m: *Match, index: u32, target: Vec) !Vec {
    var best: f32 = 1e9;
    var result: ?Vec = null;
    for (0..70) |xx| for (0..55) |yy| {
        const p = Vec{ .x = @as(f32, @floatFromInt(xx)) * 4 - 138, .y = @as(f32, @floatFromInt(yy)) * 4 - 108 };
        const d = p.sub(target).len2();
        if (d < best and m.location(index, p, -1) != null) {
            result = p;
            best = d;
        }
    };
    return result orelse error.NoPoint;
}
fn place(m: *Match, name: []const u8, near: Vec) !i64 {
    for (m.data().shop, 0..) |s, i| if (std.mem.eql(u8, name, s.name)) {
        const idx: u32 = @intCast(i);
        try m.apply(act(.place, .{ .op = 0, .shop = idx, .pos = try point(m, idx, near) }));
        return m.towers.items[m.towers.items.len - 1].id;
    };
    return error.NoShop;
}
fn ability(m: *Match, comptime name: anytype) *Slot {
    for (m.abilities.slots.items) |*s| if (s.effect(name) != null) return s;
    unreachable;
}
fn upgrade(m: *Match, t: i64, path: u32, n: u32) !void {
    for (0..n) |_| try m.apply(act(.upgrade, .{ .op = 0, .id = t, .path = path }));
}
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    const snap = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], a, .limited(536870912));
    const models = try std.Io.Dir.cwd().readFileAlloc(init.io, args[2], a, .limited(536870912));
    const bytes = try @import("ingest.zig").pack(snap, models);
    defer std.heap.page_allocator.free(bytes);
    const c = try @import("catalog/archive.zig").open(bytes);
    defer c.release();
    const fresh = try Match.create(c, 123);
    defer fresh.destroy();
    const d = fresh.data();
    var count: u32 = 0;
    for (d.setup.layers, d.info, 0..) |layer, info, i| {
        if (layer.encounter == none) continue;
        const q = d.setup.encounters[layer.encounter];
        if (!q.family().main()) continue;
        if (args.len >= 4 and !std.mem.startsWith(u8, info.name, args[3])) continue;
        const m = try Match.create(c, 123);
        defer m.destroy();
        m.cash = 1_000_000;
        m.lives = 1_000_000_000;
        const id = try place(m, "SniperMonkey", .{ .x = -135, .y = -98 });
        try upgrade(m, id, 0, 1);
        m.tower(id).?.ready = 100_000;
        try m.start();
        const w = &m.world.?;
        const f = std.math.clamp(w.data.paths[0].spawn + w.data.paths[0].boss_spawn, 0, w.data.paths[0].length);
        const spawn = @import("catalog/model.zig").Spawn{ .frame = 1, .layer = @intCast(i), .path = 0, .hp = layer.hp };
        w.data.schedule = &.{spawn};
        errdefer out("FAILED {s} at tick {d}\n", .{ info.name, m.tick });
        try m.advance(1, false);
        try check(w.boss.actors.items.len == 1 and w.bloons.items[0].distance == f);
        try m.advance(1, false);
        const actor = &w.boss.actors.items[0];
        const boss = actor.bloon(w).?;
        const initial = actor.maximum;
        const skull_hp: u32 = @intFromFloat(@as(f32, @floatFromInt(initial)) * q.skulls[0]);
        const slot: u32 = 0;
        const layer_index = if (q.behavior == .Diamondback) w.indexOf(w.boss.actors.items[1].id).? else w.indexOf(boss.id).?;
        if (q.behavior == .Lych) try check(m.tower(id).?.sale(d.sell) == @ceil((d.sell - q.behavior.Lych.worth) * m.tower(id).?.worth));
        if (q.behavior == .Dreadbloon) {
            try check(actor.armour == q.behavior.Dreadbloon.amount);
            if (@import("boss/runtime.zig").blocked(w, boss, slot)) {
                @constCast(&w.data.weapons[slot]).category = 32;
            }
        }
        if (actor.armour != 0) {
            errdefer out("armour remains {d}, immunity={d}, hp={d} expected={d}\n", .{ actor.armour, actor.immunity, boss.hp, initial });
            try injure(w, layer_index, slot, actor.armour + 1);
            try check(boss.hp == initial and actor.armour == 0);
        }
        try injure(w, layer_index, slot, initial - skull_hp + 500);
        try m.harvest(w);
        try m.advance(2, false);
        const owner = &w.boss.actors.items[0];
        errdefer out("owner skulls={d} hp={d} expected={d} armor={d} invuln={} heat={d}\n", .{ owner.skulls, owner.bloon(w).?.hp, skull_hp, owner.armour, owner.invulnerable, owner.heat.value });
        try check(owner.skulls == 1);
        if (q.prevent) try check(owner.bloon(w).?.hp == skull_hp);
        switch (q.behavior) {
            .Bloonarius => try check(w.bloons.items.len > 1),
            .Vortex => try check(owner.invulnerable and owner.reflect > 0),
            .Blastapopoulos => try check(owner.invulnerable and owner.heat.value > 0),
            .Phayze => try check(owner.invulnerable and owner.armour > 0 and owner.portal.redirect != null),
            .Lych => try check(owner.invulnerable and owner.armour > 0),
            .Dreadbloon => try check(owner.armour != 0 and owner.immunity == q.behavior.Dreadbloon.immunities[1]),
            .Diamondback => try check(w.boss.actors.items.len > 3 and w.boss.actors.items[2].bloon(w) == null),
            else => unreachable,
        }
        if (q.tier == 1 and !q.elite) {
            const branch = try m.fork();
            defer branch.destroy();
            try check(branch.world.?.boss.actors.items.ptr != w.boss.actors.items.ptr);
            try m.advance(400, false);
            try branch.advance(400, false);
            try check(branch.world.?.bloons.items.len == w.bloons.items.len);
            for (branch.world.?.bloons.items, w.bloons.items) |a1, a2| try check(a1.id == a2.id and a1.layer == a2.layer and a1.hp == a2.hp and a1.distance == a2.distance);
            out("verified {s} {d} entities\n", .{ info.name, w.bloons.items.len });
        }
        count += 1;
    }
    out("verified {d} profiles\n", .{count});
}
const none = @import("catalog/model.zig").none;
fn injure(w: *@import("sim/world.zig").World, index: usize, slot: u32, points: u32) !void {
    try @import("combat/damage.zig").degrade(w, null, index, w.data.weapons[slot].attack, slot, points, &.{});
}
