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
        budget -= try launch(s, w, slot, i, null);
    }
    if (budget != s.hooks) w.fire_count += 1;
}

// The PCAT 117 hook pool shares damage and travel across the ten
// Navarch weapons. Retain their individual local ejection markers.
const markers = [_][3]f32{
    .{ 7, 21, 3.5 },             .{ -7, 21, 3.5 },           .{ 14.5, 7, 3.5000005 },
    .{ 7, -6, 3.5000005 },       .{ -7, -6, 3.5000005 },     .{ -14.5, 7, 3.5000005 },
    .{ -11.3, 15.8, 3.5000005 }, .{ 11.3, 15.8, 3.5000005 }, .{ 11.3, 2.7, 3.5000005 },
    .{ -11.3, 2.7, 3.5000005 },
};

pub fn bind(m: anytype, w: *World, pool: *const Pool) !*const Pool {
    const bound = try w.alloc.create(Pool);
    bound.* = pool.*;
    const base = m.data().setup.attacks;
    const id = try m.bank.derive(m.storage.allocator(), base, pool.spec.attack, .{ .inherit = markers[0] }, &.{});
    const attack = &m.bank.values.items[id - base.len];
    attack.weapon_name = "WeaponModel_Weapon";
    attack.projectile_name = "ProjectileModel_Projectile";
    attack.period = 4;
    attack.pierce = 9999999;
    bound.spec.attack = id;
    w.variants = m.bank.values.items;
    return bound;
}

fn launch(s: *const Spec, w: *World, slot: u32, i: usize, marker: ?[3]f32) !u32 {
    const src = &w.data.weapons[slot];
    const b = &w.bloons.items[i];
    const used = s.cost(w.data.layers[b.layer].tags);
    // SetTarget (ff3b80) rolls offsets for each additional rope.
    if (w.data.layers[b.layer].circles.len > 0) for (1..used) |_| {
        _ = w.rng.double();
        _ = w.rng.double();
    };
    // GrappleEmission.Emit (f32a90) installs the grapple tag. Its
    // mutator (f33420) makes the target invulnerable during travel.
    if (marker != null) b.invulnerable = true;
    const pos = if (marker) |e| src.pos.add(@import("weapon.zig").ejectOffset(.{ .y = 1 }, e)) else src.pos;
    try w.addShot(.{
        .id = w.next_shot,
        .attack = s.attack,
        .weapon = slot,
        .pos = pos,
        .origin = pos,
        .dir = .{},
        .height = src.height + if (marker) |e| e[2] else 0,
        .ttl = 600,
        .pierce = if (marker != null) w.attack(s.attack).pierce else 1,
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
    const marker = markers[(self.pool.capacity - self.left) % markers.len];
    self.left -= try launch(spec, w, self.slot, i, marker);
    try w.fires.append(w.alloc, .{ .owner = self.owner, .attack = spec.attack, .rate = w.attack(spec.attack).period, .offset = 0, .last = w.clock });
    if (self.left != 0) {
        self.ready = w.clock +| self.pool.gap;
    } else {
        // GrappleEmission.Emit (f32a90) passes the weapon's ejection
        // point to MultiHookManager.SetHooksNoLongerAvailable (10778f0).
        const origin = src.pos.add(@import("weapon.zig").ejectOffset(.{ .y = 1 }, marker));
        const distance = @sqrt(w.bloons.items[i].pos.sub(origin).len2());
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
        if (distance < p.radius or distance <= s.tow) {
            p.ttl = 0;
            return false;
        }
        // TravelTowardsEmitTower.Process (101cc10) normalizes by
        // direct division before scaling. Rounding affects later steps.
        p.pos.x += to.x / distance * s.tow;
        p.pos.y += to.y / distance * s.tow;
        return true;
    }
    const index = w.indexOf(p.target) orelse {
        p.ttl = 0;
        return false;
    };
    const b = &w.bloons.items[index];
    const managed = if (w.hooks) |h| h.pool.spec.attack == p.attack else false;
    if (managed and p.elapsed == 30) b.invulnerable = false;
    if (!w.data.layers[b.layer].moab or (b.invulnerable and !(managed and p.elapsed < 30))) {
        p.ttl = 0;
        return false;
    }
    const delta = b.pos.sub(p.pos);
    const z = @import("../bloons/geometry.zig").height(b, w);
    const dz = z - p.height;
    const radius = w.data.layers[b.layer].radius;
    if (delta.len2() - radius * radius > p.step * p.step) {
        const d = @sqrt(delta.len2() + dz * dz);
        p.pos.x += delta.x / d * p.step;
        p.pos.y += delta.y / d * p.step;
        p.height += dz / d * p.step;
    } else {
        p.pos = b.pos;
        p.height = z;
        if (managed) {
            p.pierce -= 1;
            b.invulnerable = false;
        }
        s.returning = true;
        s.wave = b.wave;
        try @import("../combat/damage.zig").degrade(w, p, index, p.attack, p.weapon, 1000000000, &.{});
    }
    return true;
}
