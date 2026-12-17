//! Offline support and targeted ability audit for a standard Logs catalog.
const std = @import("std");
const sim = @import("sim/match.zig");
const probe = @import("offline/probe.zig");
const Vec = @import("core/track.zig").Vec;

fn place(m: *sim.Match, name: []const u8, origin: Vec) !i64 {
    const shop: u32 = for (m.data().shop, 0..) |s, i| {
        if (std.mem.eql(u8, s.name, name)) break @intCast(i);
    } else return error.MissingShop;
    var best = std.math.inf(f32);
    var pos: ?Vec = null;
    for (m.catalog.grid[shop]) |p| {
        const d = p.pos.sub(origin).len2();
        if (d >= best or m.location(shop, p.pos, -1) == null) continue;
        best = d;
        pos = p.pos;
    }
    try m.apply(.{ .op = @backingInt(sim.Op.place), .shop = shop, .pos = pos orelse return error.NoSite, .points = 1 });
    return m.next_id - 1;
}

fn upgrade(m: *sim.Match, id: i64, paths: []const u32) !void {
    for (paths) |p| try m.apply(.{ .op = @backingInt(sim.Op.upgrade), .id = id, .path = p });
}

fn reach(m: *sim.Match, id: i64) f32 {
    return m.effectiveRange(m.tower(id).?);
}

fn price(m: *sim.Match, dart: i64) !f32 {
    const offer = m.upgradeOffer(m.tower(dart).?, 0) orelse return error.MissingUpgrade;
    return offer.cost;
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 2) return error.ExpectedCatalog;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], a, .limited(512 << 20));
    const c = try @import("catalog/archive.zig").open(bytes);
    defer c.release();
    const m = try sim.Match.create(c, 42);
    defer m.destroy();
    try probe.prepare(m);
    const dart = try place(m, "DartMonkey", .{});
    const base = reach(m, dart);
    const full = try price(m, dart);
    if (m.tower(dart).?.camo) return error.ExpectedPlainDart;
    const village = try place(m, "MonkeyVillage", m.tower(dart).?.pos);
    try upgrade(m, village, &.{ 2, 2, 1, 1 });
    if (reach(m, dart) != base) return error.PrematureRangeZone;
    const pending = try m.fork();
    defer pending.destroy();
    try m.advance(1, false);
    if (reach(pending, dart) != base) return error.ForkContamination;
    try pending.advance(1, false);
    const supported = reach(m, dart);
    if (reach(pending, dart) != supported) return error.ZoneRestoreMismatch;
    const discounted = try price(m, dart);
    if (supported <= base or discounted >= full or !m.tower(dart).?.camo) return error.SupportMissing;
    const engineer = try place(m, "EngineerMonkey", .{});
    try upgrade(m, engineer, &.{ 1, 1, 1, 1 });
    try m.start();
    const slot = for (m.abilities.slots.items) |*s| {
        if (s.owner == engineer and s.effect(.overclock) != null) break s;
    } else return error.NoOverclock;
    slot.timer.remaining = 0;
    const control = try m.fork();
    defer control.destroy();
    const cast = sim.Action{ .op = @backingInt(sim.Op.ability), .id = slot.id, .target = village };
    try m.apply(cast);
    const normal = reach(control, village);
    const boosted = reach(m, village);
    if (boosted <= normal or m.abilities.get(cast.id).?.usable(m)) return error.OverclockMissing;
    if (!control.abilities.get(cast.id).?.usable(control)) return error.ForkContamination;
    try m.apply(.{ .op = @backingInt(sim.Op.sell), .id = village });
    if (reach(m, dart) != base or try price(m, dart) != full or m.tower(dart).?.camo) return error.StaleSupport;
    if (try price(control, dart) != discounted or !control.tower(dart).?.camo) return error.ForkContamination;
    std.debug.print("Dart range {d} -> {d}, upgrade {d} -> {d}, Overclock village range {d} -> {d}. Sale restored the Dart. Control unchanged.\n", .{ base, supported, full, discounted, normal, boosted });
}
