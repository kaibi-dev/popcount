//! A deployment chooses its type when fired. Expiration and independent
//! sentry weapon clocks advance only during active rounds.
const model = @import("../catalog/model.zig");
const Vec = @import("../core/track.zig").Vec;
const World = @import("../sim/world.zig").World;
const Shot = @import("../combat/projectile.zig").Shot;
const Cycle = @import("weapon.zig").Cycle;

pub const Design = struct {
    name: []const u8 = "",
    position_at_target: bool = false,
    inherit_rotation: bool = false,
    height: f32 = 0,
    attack: u32,
    lifespan: u32,
    expiry: u32 = model.none,
};

pub const Kind = enum { other, Pink, Black, White, Lead, Purple, Zebra, Rainbow, Ceramic, Moab, Bfb, Zomg, Ddt, Bad };

const Counts = struct {
    table: [1 + @backingInt(Kind.Bad)]u32 = @splat(0),
    total: u32 = 0,

    fn get(self: *const Counts, kind: Kind) u32 {
        return self.table[@backingInt(kind)];
    }

    fn p(self: *const Counts, kind: Kind) f32 {
        return @as(f32, @floatFromInt(self.get(kind))) / @as(f32, @floatFromInt(@max(1, self.total)));
    }
};

// Enumerable.Average(IEnumerable<float>) sums in double precision.
fn score(values: []const f32, bonus: ?f32, count: u32) f32 {
    var sum: f64 = 0;
    for (values) |v| sum += v;
    if (bonus) |v| sum += v;
    const n: f64 = @floatFromInt(values.len + @as(usize, @intFromBool(bonus != null)));
    return @as(f32, @floatCast(sum / n)) - @as(f32, @floatFromInt(count)) * 0.01;
}

// CreateTypedTower.CalculateTowerModel (fd65e0) compares scores with strict
// greater-than, so ties retain the earlier design in the model.
pub fn expert(world: *const World) u8 {
    var n = Counts{};
    for (world.bloons.items) |b| {
        if (b.hp == 0) continue;
        n.table[@backingInt(world.data.layers[b.layer].kind)] += 1;
        n.total += 1;
    }
    var existing: [4]u32 = @splat(0);
    for (world.sentries.items) |s| {
        if (world.attack(s.spawner).sentries.len == 4) existing[s.choice] += 1;
    }
    const crush, const boom, const cold, const energy = existing;
    const scores = [4]f32{
        score(&.{ n.p(.Ceramic), n.p(.Purple) }, if (crush == 0 and n.get(.Ceramic) > 14) 1.5 else null, crush),
        score(&.{ n.p(.Lead), -n.p(.Black), n.p(.Moab) * -0.5 }, if (boom < cold and n.get(.Pink) > 19) 1.5 else null, boom),
        score(&.{ n.p(.Pink), n.p(.Purple), n.p(.Ceramic), -n.p(.Lead), -n.p(.White) }, if (cold < boom and n.get(.Pink) > 19) 1.5 else null, cold),
        score(&.{ n.p(.Zebra), n.p(.Rainbow), n.p(.Moab), 2 * n.p(.Bfb), 4.5 * n.p(.Zomg), 2.5 * n.p(.Ddt), 10 * n.p(.Bad), -n.p(.Purple) }, if (n.get(.Moab) > 9 and (cold == 0 or crush == 0)) -4 else null, energy),
    };
    var best: u8 = 0;
    for (scores, 0..) |value, i| if (value > scores[best]) {
        best = @intCast(i);
    };
    return best;
}

// Keep simulated child IDs separate from player purchases and Phoenix.
pub fn key(id: u32) i64 {
    return 0x200000000 + @as(i64, id);
}

pub const Unit = struct {
    // The deployment projectile is unique, including after list compaction.
    id: u32 = model.none,
    next_bloon: u32 = 0,
    next_shot: u32 = 0,
    damage: u64 = 0,
    pops: u64 = 0,
    slot: u32,
    spawner: u32,
    choice: u8,
    pos: Vec,
    rotation: f32 = 0,
    height: f32,
    mode: model.Target,
    expires: u32,
    ready: u32 = 0,
    volley: u32 = 0,
    fraction: f32 = 0,

    pub fn create(world: *World, shot: *const Shot) !void {
        if (world.sentries.items.len >= model.max_entities) return error.TooManySentries;
        const parent = world.data.weapons[shot.weapon];
        const attack = world.attack(shot.attack);
        const design = attack.sentries[shot.motion.choice];
        // CreateTower.Exhausted (fd4f30) can use the exact target instead
        // of the interpolated projectile. Typed towers (fd6d30) use terrain Z.
        const target = design.position_at_target and attack.arrival != null;
        const pos = if (target) shot.motion.end else shot.pos;
        const height = if (attack.sentries.len == 4) world.data.terrain.elevation(pos) else if (target) shot.motion.end_z else shot.height + design.height;
        try world.sentries.append(world.alloc, .{
            .id = shot.id,
            .next_bloon = world.next_bloon,
            .next_shot = world.next_shot,
            .slot = shot.weapon,
            .spawner = shot.attack,
            .choice = shot.motion.choice,
            .pos = pos,
            .rotation = if (design.inherit_rotation) shot.motion.deployment_rotation else 0,
            .height = height,
            .mode = if (parent.sold) .First else parent.mode,
            .expires = world.tick +| design.lifespan,
        });
    }

    pub fn advance(self: *Unit, world: *World) !void {
        const design = world.attack(self.spawner).sentries[self.choice];
        if (world.tick >= self.expires) {
            if (design.expiry != model.none) {
                const blast = @import("../combat/projectile.zig").Emission{ .weapon = self.slot, .attack = design.expiry, .pos = self.pos, .height = self.height };
                try blast.release(world);
                try world.flush();
            }
            return;
        }
        if (self.ready > world.tick) return;
        const parent = world.data.weapons[self.slot];
        const weapon = model.Weapon{ .owner = parent.owner, .pos = self.pos, .height = self.height, .mode = self.mode, .attack = design.attack, .income = parent.income, .ready = self.ready };
        var cycle = Cycle{ .ready = self.ready, .volley = self.volley, .fraction = self.fraction };
        cycle.sentry = self.id;
        cycle.sentry_rotation = self.rotation;
        try cycle.fireAs(world, self.slot, null, weapon);
        self.ready = cycle.ready;
        self.volley = cycle.volley;
        self.fraction = cycle.fraction;
    }
};

pub fn compact(world: *World) void {
    var count: usize = 0;
    for (world.sentries.items) |*unit| {
        if (world.tick < unit.expires) {
            world.sentries.items[count] = unit.*;
            count += 1;
        }
    }
    world.sentries.items.len = count;
}
