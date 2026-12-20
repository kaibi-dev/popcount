const track = @import("../../core/track.zig");
const Bloon = @import("../../catalog/types/bloon.zig").Bloon;
const World = @import("../world.zig").World;
const lightning = @import("lightning.zig");
const model = @import("../../catalog/model.zig");
const Vec = track.Vec;
const std = @import("std");

pub const Contact = struct {
    index: usize,
    distance: f64,

    pub fn less(_: void, a: Contact, b: Contact) bool {
        return a.distance < b.distance or (a.distance == b.distance and a.index < b.index);
    }
};

pub const Shot = struct {
    sentry: u32 = model.none,
    id: u32,
    factory_slot: u32 = model.none,
    // EmitOnDamage.Collide (fe17a0) adds the struck layerId to every
    // child, separately from inherited hits on the whole lineage.
    travel_due: bool = false,
    remains_damage: ?u32 = null,
    zone_position: ?Vec = null,
    magnetic_immune: ?u32 = null,
    // Set only by weapon emission. Map actors can upgrade in place, and
    // imported shots may have independent travel state even on a plain model.
    straight: bool = false,
    orbit_index: u32 = model.none,
    shred_hit: bool = false,
    last_collision_check: u32 = 0,
    weapon: u32,
    attack: u32,
    pos: Vec,
    dir: Vec,
    ttl: u32,
    pierce: f32,
    height: f32,
    elapsed: u32 = 0,
    rounds: u32 = 0,
    carrier: ?model.Carrier = null,
    hits: std.ArrayList(u32) = .empty,
    target: u32 = 0,
    inherit_camo: bool = false,
    step: f32,
    radius: f32,
    origin: Vec,
    scatter: ?[]const @import("../../catalog/types/supply.zig").Spot = null,
    events: []model.EventState = &.{},
    motion: @import("../../catalog/types/flight.zig").Motion = .{},
    bolt: ?lightning.Bolt = null,

    pub fn retainTarget(self: *Shot, a: *const model.Attack, ref: @import("../../catalog/types/flight.zig").EmissionTarget) void {
        for (a.triggers) |trigger_spec| if (trigger_spec.kind == .exhaust_fraction) {
            self.motion.emission_target = ref;
            break;
        };
    }

    pub fn consume(self: *Shot, amount: f32) void {
        // Projectile.CollideBloon exhausts below one, even if the model
        // retained a fraction from a support buff.
        self.pierce -= amount;
        if (self.pierce < 1) self.pierce = 0;
    }

    pub fn load(alloc: std.mem.Allocator, old: model.ExistingShot, chains: *std.ArrayList(*lightning.Chain)) !Shot {
        var shot = Shot{
            .id = old.id,
            .sentry = old.sentry,
            .weapon = old.weapon,
            .attack = old.attack,
            .pos = old.pos,
            .dir = old.dir,
            .ttl = old.ttl,
            .pierce = old.pierce,
            .height = old.height,
            .elapsed = old.elapsed,
            .last_collision_check = old.last_collision_check,
            .rounds = old.rounds,
            .carrier = old.carrier,
            .target = old.target,
            .inherit_camo = old.inherit_camo,
            .step = old.step,
            .radius = old.radius,
            .origin = old.origin,
            .events = try alloc.dupe(model.EventState, old.events),
            .motion = old.motion,
            .bolt = if (old.bolt) |b| try lightning.Bolt.restore(alloc, chains, b) else null,
        };
        try shot.hits.appendSlice(alloc, old.hits);
        return shot;
    }

    pub fn save(self: Shot) model.ExistingShot {
        return .{
            .id = self.id,
            .sentry = self.sentry,
            .weapon = self.weapon,
            .attack = self.attack,
            .pos = self.pos,
            .dir = self.dir,
            .ttl = self.ttl,
            .pierce = self.pierce,
            .height = self.height,
            .elapsed = self.elapsed,
            .last_collision_check = self.last_collision_check,
            .rounds = self.rounds,
            .carrier = self.carrier,
            .hits = self.hits.items,
            .target = self.target,
            .inherit_camo = self.inherit_camo,
            .step = self.step,
            .radius = self.radius,
            .origin = self.origin,
            .events = self.events,
            .motion = self.motion,
            .bolt = if (self.bolt) |b| b.save() else null,
        };
    }

    pub fn hasHit(self: *const Shot, id: u32) bool {
        return std.mem.findScalar(u32, self.hits.items, id) != null;
    }

    pub fn remember(self: *Shot, allocator: std.mem.Allocator, id: u32) !void {
        try self.hits.append(allocator, id);
    }

    pub const Event = enum { contact, progress, exhaust, expire, blocker };

    // HasValidBloonCollision (fb2770) uses simulation time, including
    // for the first check after Attatched (fb0720) sets the clock to zero.
    pub fn collisionDue(self: *Shot, tick: u32, interval: u32) bool {
        if (interval == 0) return true;
        if (tick -| self.last_collision_check < interval) return false;
        self.last_collision_check = tick;
        return true;
    }

    test "collision scans wait from the last check and resume immediately after contact" {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var chains: std.ArrayList(*lightning.Chain) = .empty;
        var shot = Shot{ .id = 1, .weapon = 0, .attack = 0, .pos = .{}, .dir = .{}, .ttl = 60, .pierce = 6, .height = 0, .step = 0, .radius = 6, .origin = .{} };
        try std.testing.expect(!shot.collisionDue(18, 19));
        try std.testing.expect(shot.collisionDue(19, 19));
        var copy = try Shot.load(arena.allocator(), shot.save(), &chains);
        try std.testing.expect(!copy.collisionDue(37, 19));
        try std.testing.expect(copy.collisionDue(38, 19));
        copy.last_collision_check = 0;
        try std.testing.expect(copy.collisionDue(39, 19));
        try std.testing.expect(!shot.collisionDue(20, 19));
    }

    // CarryProjectile.OnDestroy (1320a10) destroys its projectiles.
    // A later collision can remove the host effect before travel.
    pub fn carrierBloon(world: *World, host: model.Carrier) ?*const Bloon {
        const i = world.indexOf(host.host) orelse return null;
        const b = &world.bloons.items[i];
        for (b.effects) |e| {
            if (e.spec == host.spec and e.start == host.start) return b;
        }
        return null;
    }
};
