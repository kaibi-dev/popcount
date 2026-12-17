//! Psi holds a target without applying incremental damage. The duration
//! controls the weapon lock and the removal of an invulnerable mutation.
const model = @import("../../catalog/model.zig");
const World = @import("../../sim/world.zig").World;
const Bloon = @import("../../bloons/bloon.zig").Bloon;
const Shot = @import("../../combat/projectile.zig").Shot;
const status = @import("../../bloons/status.zig");
const impact = @import("../../combat/impact.zig");

pub const Scream = struct { chance: f32, low: f32, high: f32, speed: f32 };

pub const Spec = struct {
    tick: f32,
    damage: u32,
    penalty: u32,
    maximum: u32,
    super: u64,
    kill: u32,
    resonance: u32,
    scream: ?Scream = null,

    pub fn validate(q: Spec, n: usize) !void {
        if (q.tick <= 0 or q.damage <= q.penalty or q.maximum == 0 or q.kill >= n or
            (q.resonance != model.none and q.resonance >= n)) return error.InvalidPsi;
        if (q.scream) |s| if (s.chance < 0 or s.chance > 1 or s.low < 0 or s.low > s.high or s.speed <= 0) return error.InvalidPsi;
    }

    // GetFramesUntilBloonCompletelyPopped (1543ed0) uses a single
    // precision damage rate, then truncates the double precision quotient.
    fn duration(q: Spec, layer: model.Layer, hp: u32) u32 {
        const points = if (layer.tags & q.super == 0) q.damage else q.damage - q.penalty;
        const rate = (1 / q.tick) * @as(f32, @floatFromInt(points));
        const health: f64 = @floatFromInt(layer.below +| hp);
        return @intFromFloat(@min(health / rate * 60.0, @as(f64, @floatFromInt(q.maximum))));
    }

    pub fn apply(q: Spec, w: *World, shot: *Shot, b: *Bloon) !void {
        const layer = w.data.layers[b.layer];
        const frames = q.duration(layer, b.hp);
        if (q.scream) |s| {
            // PsiPsionicScream.Collide (ff9a00) consumes the chance roll
            // even at max level, where the effect is guaranteed.
            if (w.rng.double() > s.chance) {
                if (b.offTrack()) return;
                try status.clear(w, b, &.{"Knockback"});
                b.altitude = b.height(w);
                impact.move(w, b, layer.radius, s.low + w.rng.single() * (s.high - s.low));
                b.wind_step = layer.step * s.speed;
                return;
            }
        } else {
            // PsiEffect.Collide (ff96f0) also runs on the splash projectile.
            const weapon = w.data.weapons[shot.weapon];
            if (shot.weapon < w.data.firing and !weapon.sold) {
                const cycle = &w.cycles[shot.weapon];
                cycle.psi_ready = w.tick +| w.attack(weapon.attack).period +| frames;
            }
            b.effects = &.{};
            status.refresh(b, w);
            b.wind_step = 0;
            b.shove_until = 0;
            w.check_psi = true;
        }
        b.psi = .{ .end = w.clock +| @max(1, frames), .slot = shot.weapon, .attack = shot.attack };
        b.invulnerable = true;
        b.speed = 0;
        w.holds += 1;
    }
};

pub const Hold = struct {
    end: u32,
    slot: u32,
    attack: u32,

    // PsiBloonBehavior.OnDestroy (135edb0) emits the resonance burst
    // before destroying the complete remaining hierarchy of the target.
    pub fn finish(self: Hold, w: *World, index: usize) !void {
        const b = &w.bloons.items[index];
        const q = w.attack(self.attack).psi.?;
        b.psi = null;
        b.invulnerable = false;
        w.holds -|= 1;
        if (q.resonance != model.none) {
            const burst = @import("../../combat/projectile.zig").Emission{ .weapon = self.slot, .attack = q.resonance, .pos = b.pos, .height = b.height(w) };
            try burst.release(w);
        }
        try @import("../../combat/damage.zig").degrade(w, null, index, q.kill, self.slot, @intCast(@min(0xffffffff, b.hp +| w.data.layers[b.layer].below)), &.{});
    }
};

// CheckEndOfRoundCap (ff9340) and PsiBloonBehavior.OnBloonDegrade
// (135eac0) shorten all remaining holds after the last free target dies.
pub fn cap(w: *World) void {
    w.check_psi = false;
    if (w.holds == 0 or w.cursor < w.data.schedule.len) return;
    for (w.bloons.items) |b| if (b.hp != 0 and b.psi == null) return;
    for (w.bloons.items) |*b| {
        if (b.psi) |*hold| hold.end = @min(hold.end, w.clock +| 180);
    }
}
