//! Warcry.GetTarget, ProcessAttack and Process (1257120, 1257c90,
//! 1258240). The end of each pass becomes the origin of the next search.
const match = @import("../../sim/match.zig");
const casting = @import("../abilities/casting.zig");
const Vec = @import("../../core/track.zig").Vec;
const World = @import("../../sim/world.zig").World;

pub const Spec = struct {
    attack: u32,
    interval: u32,
    duration: u32,
    distance: f32,
    range: f32,

    pub fn available(q: Spec, m: *const match.Match, t: *const match.Tower) bool {
        const w = if (m.world) |*world| world else return false;
        const slot = casting.primary(w.data.weapons[0..w.data.firing], t.id) orelse return false;
        return q.target(w, slot, t.pos) != null;
    }

    fn target(q: Spec, w: *const World, slot: u32, origin: Vec) ?usize {
        var weapon = w.data.weapons[slot];
        weapon.pos = origin;
        var search = w.attack(q.attack).*;
        search.reach = q.range;
        search.camo = true;
        search.through = true;
        search.filter = .{};
        const aim = @import("../../bloons/bloon.zig").select(w, weapon, &search, null, null) orelse return null;
        return w.indexOf(aim.id);
    }
};

pub const Active = struct {
    due: u32,
    end: u32,
    pos: Vec,
    height: f32,

    pub fn advance(self: *Active, m: *match.Match, owner: i64, q: Spec, tick: u32) !bool {
        if (tick >= self.end) return false;
        try m.ensureBound();
        const w = &m.world.?;
        const slot = casting.primary(w.data.weapons[0..w.data.firing], owner) orelse return false;
        const i = q.target(w, slot, self.pos) orelse return false;
        const b = &w.bloons.items[i];
        const center = b.pos;
        const height = b.height(w);
        const delta = center.sub(self.pos);
        const dz = height - self.height;
        const length = @sqrt(delta.len2() + dz * dz);
        const scale = if (length > 0) q.distance * 0.5 / length else 0;
        const half = delta.scaled(scale);
        const order = @import("../../combat/projectile.zig").Emission{
            .weapon = slot,
            .attack = q.attack,
            .pos = center.sub(half),
            .height = height - dz * scale,
            .direction = delta.rotation(),
        };
        try order.release(w);
        try w.flush();
        m.next_shot = w.next_shot;
        m.rng = w.rng;
        self.pos = center.add(half);
        self.height = height + dz * scale;
        self.due = tick +| q.interval;
        return true;
    }
};
