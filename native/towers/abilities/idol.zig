//! WindyZone uses entry events. Preserve occupied zones across rebinds by
//! deployment ID, even when a lower-index idol has disappeared.
const std = @import("std");
const World = @import("../../sim/world.zig").World;
const Bloon = @import("../../bloons/bloon.zig").Bloon;
const Wind = @import("../../powers/items.zig").Wind;
const Store = @import("../heroes/geraldo.zig").Store;
const Vec = @import("../../core/track.zig").Vec;

pub const Zone = struct {
    owner: i64,
    pos: Vec,
    cfg: *const Wind,
    index: u32,

    // WindyZone.BloonEnter (10ec020). Regulars use the current index,
    // blimps the incremented index. A successful stun consumes two rolls.
    fn enter(self: *Zone, w: *World, b: *Bloon) !void {
        const layer = w.data.layers[b.layer];
        if (b.offTrack() or layer.slow_immune or layer.rock or layer.kind == .Bad) return;
        const q = self.cfg;
        if (!layer.moab) {
            const n = self.index;
            self.index +%= 1;
            if (n % q.period != 0) return;
            try @import("../../combat/impact.zig").blow(w, b, .{
                .low = q.min,
                .high = q.max,
                .speed = q.speed,
                .chance = q.chance,
                .constant = 0,
                .scale = 1,
                .tags = 0,
                .moab = false,
                .match = 0,
                .inclusive = false,
            });
            return;
        }
        const stun = switch (layer.kind) {
            .Moab => q.stun[0],
            .Bfb => q.stun[1],
            .Zomg, .Ddt => q.stun[2],
            else => return,
        };
        if (stun == 0) return;
        self.index +%= 1;
        if (self.index % q.period != 0 or w.rng.double() >= q.chance or w.rng.double() >= q.chance) return;
        b.idol_stun = @max(b.idol_stun, w.clock +| stun);
    }
};

pub fn bind(w: *World, store: *const Store, old: ?*const World) !void {
    var count: usize = 0;
    for (store.units.items) |u| if (u.version.wind != null) {
        count += 1;
    };
    if (count > 32) return error.TooManyIdols;
    if (count == 0 and (old == null or old.?.idols.len == 0)) return;
    w.idols = try w.alloc.alloc(Zone, count);
    var map: [32]u32 = @splat(0);
    var i: usize = 0;
    for (store.units.items) |*u| {
        const cfg = if (u.version.wind) |*q| q else continue;
        const zone = &w.idols[i];
        zone.* = .{ .owner = u.id, .pos = u.pos, .cfg = cfg, .index = u.counter };
        if (old) |prev| for (prev.idols, 0..) |z, j| {
            if (z.owner != u.id) continue;
            zone.index = z.index;
            map[j] = @as(u32, 1) << @intCast(i);
            break;
        };
        i += 1;
    }
    for (w.bloons.items) |*b| {
        var bits = b.idols;
        b.idols = 0;
        while (bits != 0) : (bits &= bits - 1) b.idols |= map[@ctz(bits)];
    }
}

pub fn advance(w: *World) !void {
    for (w.bloons.items) |*b| {
        if (b.hp == 0) continue;
        var inside: u32 = 0;
        if (!w.data.layers[b.layer].camo or b.revealed) for (w.idols, 0..) |*zone, i| {
            if (zone.pos.sub(b.pos).len2() > zone.cfg.range * zone.cfg.range) continue;
            const bit = @as(u32, 1) << @intCast(i);
            inside |= bit;
            if (b.idols & bit == 0) try zone.enter(w, b);
        };
        b.idols = inside;
    }
}
