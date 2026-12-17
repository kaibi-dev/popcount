//! Single Out is a charge that keeps its target until it becomes invalid.
//! The tower holds its ordinary weapon while the charge is active.
const World = @import("../sim/world.zig").World;

pub const Config = struct {
    attack: u32,
    damage: u32,
    step: u32,
    minimum: u32,
    maximum: u32,
    progress: f32,
};

fn strongest(w: *const World) ?u32 {
    var best: ?u32 = null;
    var danger: f32 = -1;
    var left: f32 = 0;
    for (w.bloons.items) |b| {
        if (b.hp == 0 or b.invulnerable) continue;
        const layer = w.data.layers[b.layer];
        const distance = w.data.paths[b.path].remaining(b.distance);
        if (layer.danger < danger or (layer.danger == danger and distance >= left)) continue;
        danger = layer.danger;
        best = b.id;
        left = distance;
    }
    return best;
}

pub const Charge = struct {
    owner: i64,
    slot: u32,
    target: u32,
    start: u32,
    spec: *const Config,

    pub fn available(w: *const World) bool {
        return w.single_out == null and strongest(w) != null;
    }

    pub fn begin(w: *World, slot: u32, q: *const Config) !void {
        w.single_out = .{
            .owner = w.data.weapons[slot].owner,
            .slot = slot,
            .target = strongest(w) orelse return error.NoTarget,
            .start = w.tick,
            .spec = q,
        };
    }

    // SniperParagonAbilityWeaponBehavior.Process (fb71b0). After the
    // minimum delay, fire when lethal or near the exit or at the timeout.
    pub fn advance(c: *Charge, w: *World) !bool {
        const elapsed = w.tick - c.start;
        var index = w.indexOf(c.target);
        if (index == null or w.bloons.items[index.?].invulnerable) {
            c.target = strongest(w) orelse return false;
            index = w.indexOf(c.target);
        }
        const q = c.spec;
        if (elapsed < q.minimum) return false;
        const i = index orelse return false;
        const b = &w.bloons.items[i];
        const path = w.data.paths[b.path];
        const total = w.data.layers[b.layer].below +| b.hp;
        const points = q.damage +| q.step *| elapsed;
        if (elapsed <= q.maximum and points < total and path.progress(b.distance) < q.progress) return false;
        try @import("../combat/damage.zig").degrade(w, null, i, q.attack, c.slot, points, &.{});
        w.next_shot += 1;
        w.fire_count += 1;
        return true;
    }
};
