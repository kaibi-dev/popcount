//! Psi holds a target without applying incremental damage. The duration
//! controls the weapon lock and the removal of an invulnerable mutation.
const specs = @import("../../catalog/types/heroes.zig");
const model = @import("../../catalog/model.zig");
const World = @import("../../sim/world.zig").World;
const Bloon = @import("../../bloons/bloon.zig").Bloon;
const Shot = @import("../../combat/projectile.zig").Shot;
const status = @import("../../bloons/status.zig");
const impact = @import("../../combat/impact.zig");

pub const Scream = specs.Psi.Scream;
pub const Spec = specs.Psi.Spec;

// GetCurrentTotalHealthPrecise (13075b0) uses totalHealth, which
// follows only the first child at each split (13081a0). Effective
// health counts all siblings and would keep Psi locked for too long.
fn totalHealth(layers: []const model.Layer, b: *const Bloon) !u32 {
    var health = b.hp;
    var layer = &layers[b.layer];
    for (0..layers.len) |_| {
        if (layer.children.len == 0) return health;
        layer = &layers[layer.children[0]];
        health +|= layer.hp;
    }
    return error.InvalidLayer;
}

pub fn apply(q: Spec, w: *World, shot: *Shot, b: *Bloon) !void {
    var layer = w.data.layers[b.layer];
    layer.below = try totalHealth(w.data.layers, b) - b.hp;
    const frames = q.duration(layer, b.hp);
    if (q.scream) |s| {
        // PsiPsionicScream.Collide (ff9a00) consumes the chance roll
        // even at max level, where the effect is guaranteed.
        if (w.rng.double() > s.chance) {
            if (b.offTrack()) return;
            try status.clear(w, b, &.{"Knockback"});
            b.altitude = @import("../../bloons/geometry.zig").height(b, w);
            impact.move(w, b, layer.radius, s.low + w.rng.single() * (s.high - s.low));
            b.wind_step = layer.step * s.speed;
            return;
        }
    } else {
        // PsiEffect.Collide (ff96f0) also runs on the splash projectile.
        const weapon = w.data.weapons[shot.weapon];
        if (shot.weapon < w.data.firing and !weapon.sold) {
            const cycle = &w.cycles[shot.weapon];
            // PsiLimitProjectile.SetCanFireAt (fb5250) only extends the lock.
            cycle.psi_ready = @max(cycle.psi_ready, w.tick +| w.attack(weapon.attack).period +| frames);
        }
        b.effects = &.{};
        status.refresh(b, w);
        b.wind_step = 0;
        b.shove_until = 0;
        w.check_psi = true;
    }
    // Mutable.ProcessMute (1276ef0) consumes the collision tick too.
    // The weapon lock above still uses the full duration (ff96f0).
    b.psi = .{ .end = w.clock +| (frames -| 1), .slot = shot.weapon, .attack = shot.attack };
    b.invulnerable = true;
    b.speed = 0;
    w.holds += 1;
}

pub const Hold = specs.Psi.Hold;

// PsiBloonBehavior.OnDestroy (135edb0) emits the resonance burst
// before destroying the complete remaining hierarchy of the target.
pub fn finish(self: Hold, w: *World, index: usize) !void {
    const b = &w.bloons.items[index];
    const q = w.attack(self.attack).get(.psi).?;
    b.psi = null;
    b.invulnerable = false;
    w.holds -|= 1;
    if (q.resonance != model.none) {
        const burst = @import("../../combat/projectile.zig").Emission{ .weapon = self.slot, .attack = q.resonance, .pos = b.pos, .height = @import("../../bloons/geometry.zig").height(b, w) };
        try burst.release(w);
    }
    try @import("../../combat/damage.zig").degrade(w, null, index, q.kill, self.slot, try totalHealth(w.data.layers, b), &.{});
}

// CheckEndOfRoundCap (ff9340) and PsiBloonBehavior.OnBloonDegrade
// (135eac0) shorten all remaining holds after the last free target dies.
pub fn cap(w: *World) void {
    w.check_psi = false;
    if (w.holds == 0 or w.cursor < w.data.schedule.len) return;
    for (w.bloons.items) |b| if (b.hp != 0 and b.psi == null) return;
    for (w.bloons.items) |*b| {
        if (b.psi) |*hold| hold.end = @min(hold.end, w.clock +| (180 - 1));
    }
}
