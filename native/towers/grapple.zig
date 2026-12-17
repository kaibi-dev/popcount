//! TargetGrapplable (1116960), GrappleEmission (f32a90), and MoabTakedown
//! (ff2a40). There is one projectile per target even for a multi-hook pull.
const specs = @import("../catalog/types/weapons.zig");
const World = @import("../sim/world.zig").World;
const Shot = @import("../combat/projectile.zig").Shot;
pub const Spec = specs.Grapple.Spec;

fn next(s: *const Spec, w: *const World, camo: bool, budget: u32) ?usize {
    var best: ?usize = null;
    var danger: f32 = -1;
    candidates: for (w.bloons.items, 0..) |*b, i| {
        if (b.hp == 0 or b.invulnerable) continue;
        const layer = &w.data.layers[b.layer];
        if (!layer.moab or layer.tags & s.excluded != 0 or layer.danger <= danger) continue;
        if (layer.camo and !b.revealed and !camo and !s.detect) continue;
        if (s.cost(layer.tags) > budget) continue;
        // The grapple tag reserves the target for thirty frames.
        for (w.shots.items) |p| {
            if (p.target == b.id and p.motion.hook != null and p.elapsed < 30) continue :candidates;
        }
        best = i;
        danger = layer.danger;
    }
    return best;
}

pub fn available(s: *const Spec, w: *const World, camo: bool) bool {
    return next(s, w, camo, s.hooks) != null;
}

pub fn fire(s: *const Spec, w: *World, slot: u32, camo: bool) !void {
    var budget = s.hooks;
    while (budget > 0) {
        const i = next(s, w, camo, budget) orelse break;
        budget -= try launch(s, w, slot, i);
    }
    if (budget != s.hooks) w.fire_count += 1;
}

fn launch(s: *const Spec, w: *World, slot: u32, i: usize) !u32 {
    const src = &w.data.weapons[slot];
    const b = &w.bloons.items[i];
    const used = s.cost(w.data.layers[b.layer].tags);
    // SetTarget (ff3b80) rolls offsets for each additional rope.
    if (w.data.layers[b.layer].circles.len > 0) for (1..used) |_| {
        _ = w.rng.double();
        _ = w.rng.double();
    };
    try w.addShot(.{
        .id = w.next_shot,
        .attack = s.attack,
        .weapon = slot,
        .pos = src.pos,
        .origin = src.pos,
        .dir = .{},
        .height = src.height,
        .ttl = 600,
        .pierce = 1,
        .radius = s.radius,
        .target = b.id,
        .step = s.speed * (1.0 / 60.0),
        .motion = .{ .hook = .{ .tow = s.tow * (1.0 / 60.0), .bonus = s.bonus } },
    });
    w.next_shot += 1;
    return used;
}

pub const Pool = specs.Grapple.Pool;
pub const Manager = @import("../sim/state/towers.zig").Grapple.Manager;

pub fn advanceManager(self: *Manager, w: *World) !void {
    const src = &w.data.weapons[self.slot];
    if (self.ready > w.clock or w.tick < src.not_before or w.clock < src.muted_until) return;
    if (self.left == 0) self.left = self.pool.capacity;
    const spec = &self.pool.spec;
    const i = next(spec, w, self.camo, self.left) orelse return;
    const distance = @sqrt(w.bloons.items[i].pos.sub(src.pos).len2());
    self.left -= try launch(spec, w, self.slot, i);
    w.fire_count += 1;
    if (self.left != 0) {
        self.ready = w.clock +| self.pool.gap;
    } else {
        const tow: u32 = @intFromFloat(@max(0, (distance - spec.radius) / (spec.tow * (1.0 / 60.0))));
        self.ready = w.clock +| self.pool.reload +| tow;
    }
}

pub const State = specs.Grapple.State;

pub fn advance(s: *State, w: *World, p: *Shot) !bool {
    p.elapsed += 1;
    p.ttl -|= 1;
    if (p.ttl == 0) return false;
    if (s.returning) {
        const to = p.origin.sub(p.pos);
        const distance = @sqrt(to.len2());
        if (distance <= @max(s.tow, p.radius)) {
            p.ttl = 0;
            return false;
        }
        p.pos = p.pos.add(to.scaled(s.tow / distance));
        return true;
    }
    const index = w.indexOf(p.target) orelse {
        p.ttl = 0;
        return false;
    };
    const b = &w.bloons.items[index];
    if (!w.data.layers[b.layer].moab or b.invulnerable) {
        p.ttl = 0;
        return false;
    }
    const delta = b.pos.sub(p.pos);
    const distance = @sqrt(delta.len2());
    if (distance > p.step) {
        p.pos = p.pos.add(delta.scaled(p.step / distance));
    } else {
        p.pos = b.pos;
        s.returning = true;
        s.wave = b.wave;
        try @import("../combat/damage.zig").degrade(w, p, index, p.attack, p.weapon, 1000000000, &.{});
    }
    return true;
}
