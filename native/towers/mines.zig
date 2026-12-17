//! Brickell's placed mine uses absolute simulation time for delivery.
//! Deployed sea mines share a fire lock in active round time.
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const Match = @import("../sim/match.zig").Match;
const Shot = @import("../combat/projectile.zig").Shot;
const Vec = @import("../core/track.zig").Vec;
const place = @import("../maps/placement.zig");

pub const Placement = struct {
    delay: u32,
    radius: f32,
    attack: u32,
    surfaces: []const place.Surface,

    pub fn site(self: Placement, m: *const Match, pos: Vec) ?place.Location {
        // The mock tower ignores overlaps and requires a water surface.
        return place.location(m.data().setup.terrain.areas, self.surfaces, 0, .{ .radius = self.radius }, &.{}, pos, .{});
    }
};

pub const Pending = struct {
    due: u32,
    attack: u32,
    pos: Vec,
    height: f32,

    // PlaceProjectileAt.Process (1182370) retains the validated point.
    pub fn emit(self: Pending, m: *Match, owner: i64) !void {
        try m.ensureBound();
        const w = &m.world.?;
        const slot = @import("abilities/casting.zig").primary(w.data.weapons[0..w.data.firing], owner) orelse return;
        const order = @import("../combat/projectile.zig").Emission{
            .weapon = slot,
            .attack = self.attack,
            .pos = self.pos,
            .height = self.height,
        };
        try order.release(w);
        try w.flush();
        m.next_shot = w.next_shot;
        m.rng = w.rng;
    }
};

pub const Chain = struct {
    duration: u32,
    multiplier: f32,
    speed: f32,
};

pub const Blast = struct {
    owner: i64,
    until: u32,
    rules: Chain,

    pub fn active(self: Blast, w: *const World, slot: u32) bool {
        return w.clock < self.until and self.owner == w.data.weapons[slot].owner;
    }

    // BrickellFreezeMinesAbilityBuff.Activate (114c7f0) restarts the
    // lock on existing mines using the shortened interval.
    pub fn apply(self: Blast, w: *World) void {
        w.blast = self;
        for (w.shots.items) |*shot| {
            const delay = w.attack(shot.attack).mine_delay;
            if (delay != 0 and w.data.weapons[shot.weapon].owner == self.owner)
                shot.motion.mine_until = w.clock +| interval(w, shot.weapon, delay);
        }
    }
};

fn interval(w: *const World, slot: u32, frames: u32) u32 {
    if (w.blast) |b| if (b.active(w, slot)) {
        return @intFromFloat(model.roundEven(@as(f32, @floatFromInt(frames)) * b.rules.multiplier));
    };
    return frames;
}

// BrickellFreezeOtherMines.Process (faedd0) adopts a sibling's pending
// deadline when an additional mine lands during a lock.
pub fn blocked(w: *const World, shot: *Shot) bool {
    if (shot.elapsed == 0 and shot.motion.mine_until == 0) {
        const owner = w.data.weapons[shot.weapon].owner;
        for (w.shots.items) |p| {
            if (p.motion.mine_until <= w.clock or w.data.weapons[p.weapon].owner != owner) continue;
            shot.motion.mine_until = p.motion.mine_until;
            break;
        }
    }
    return shot.motion.mine_until > w.clock;
}

// BrickellFreezeOtherMines.Collide (fae990).
pub fn lock(w: *World, slot: u32, frames: u32) void {
    const owner = w.data.weapons[slot].owner;
    const until = w.clock +| interval(w, slot, frames);
    for (w.shots.items) |*p| {
        if (w.attack(p.attack).mine_delay > 0 and w.data.weapons[p.weapon].owner == owner)
            p.motion.mine_until = until;
    }
}
