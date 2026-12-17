//! Projectiles see the collision grid before their travel behaviors run.
const std = @import("std");
const track = @import("../core/track.zig");
const Vec = track.Vec;
const model = @import("../catalog/model.zig");
const damage = @import("damage.zig");
const lightning = @import("lightning.zig");
const emission = @import("emission.zig");
const Rejection = @import("../sim/events.zig").Rejection;
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;

pub const Contact = struct {
    index: usize,
    distance: f64,
    pub fn less(_: void, a: Contact, b: Contact) bool {
        return a.distance < b.distance or (a.distance == b.distance and a.index < b.index);
    }
};

pub const Emission = struct {
    weapon: u32,
    attack: u32,
    pos: Vec,
    height: f32 = 0,
    direction: f32 = 0,
    previous: []const u32 = &.{},
    carrier: ?model.Carrier = null,

    pub fn release(self: Emission, world: *World) !void {
        const a = world.attack(self.attack);
        if (world.created.items.len + a.count > model.max_entities) return error.TooManyProjectiles;
        for (0..a.count) |i| {
            const angle = emission.arcAngle(a, self.direction, @intCast(i));
            var shot = Shot{
                .id = world.next_shot,
                .weapon = self.weapon,
                .attack = self.attack,
                .pos = self.pos,
                .origin = self.pos,
                .height = self.height,
                .dir = if (a.zero_rotation) .{ .y = 1 } else Vec.forward(angle),
                .ttl = a.lifetime,
                .pierce = a.pierce,
                .step = a.step,
                .radius = a.radius,
            };
            try shot.hits.appendSlice(world.alloc, self.previous);
            shot.ttl = a.duration(&world.rng);
            shot.carrier = self.carrier;
            world.next_shot += 1;
            try world.queueShot(shot);
        }
    }
};

pub const Shot = struct {
    sentry: u32 = model.none,
    id: u32,
    // Actors are processed in creation order. Only bloons already present
    // when this shot joined the process list move before its steering step.
    next_bloon_at_emit: u32 = model.none,
    factory_slot: u32 = model.none,
    // EmitOnDamage.Collide (fe17a0) adds the struck layerId to every
    // child, separately from inherited hits on the whole lineage.
    travel_due: bool = false,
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
    events: []model.EventState = &.{},
    motion: @import("flight.zig").Motion = .{},
    bolt: ?lightning.Bolt = null,

    pub fn retainTarget(self: *Shot, a: *const model.Attack, ref: @import("flight.zig").EmissionTarget) void {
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

    pub fn allows(self: *const Shot, world: *const World, b: *const Bloon, a: *const model.Attack) bool {
        return self.rejection(world, b, a) == null;
    }

    fn rejection(self: *const Shot, world: *const World, b: *const Bloon, a: *const model.Attack) ?Rejection {
        if (world.tick -| self.motion.last_contact < a.contact_delay) return .delay;
        if (b.hp == 0 or b.invulnerable or self.hasHit(b.id)) return .history;
        if (a.seek) |seek| if (seek.delay > 0) {
            if (self.elapsed + 1 < seek.delay or (self.target != 0 and b.id != self.target)) return .tracking;
        };
        if (a.bound != null and self.target != b.id and !self.motion.allow_first) return .bound;
        const layer = world.data.layers[b.layer];
        if (layer.camo and !b.revealed and !(a.sees_camo or self.inherit_camo)) return .camo;
        if (!a.collision.allows(layer, b, world)) return .filter;
        if (self.pierce < a.cost(layer, true)) return .pierce;
        if (a.carry) |q| if (self.motion.carried == 0 and layer.tags & q.targets == 0) return .carry;
        if (a.capture) |c| if (layer.tags & c.ignore != 0) return .capture;
        if (a.collision.cone > 0 and (@abs(self.dir.angleTo(b.pos.sub(self.pos))) <= a.collision.cone * 0.5) != a.collision.inside) return .cone;
        // FilterAllExceptTarget.FilterBloon (e156e0) requires both a
        // valid target and the same object ID. Losing it never opens
        // collision to a nearby bloon. Dead and invulnerable fail above.
        if (a.only_target and (self.target == 0 or b.id != self.target)) return .target;
        return null;
    }

    fn contact(self: *const Shot, world: *const World, b: *const Bloon, a: *const model.Attack) ?f64 {
        const layer = world.data.layers[b.layer];
        return self.contactAt(world, b, a, &layer, self.radius * a.scale(self.elapsed + 1, self.motion.size_base));
    }

    fn contactAt(self: *const Shot, world: *const World, b: *const Bloon, a: *const model.Attack, layer: *const model.Layer, size: f32) ?f64 {
        if (layer.circles.len != 0) {
            for (layer.circles) |circle| {
                const radius = size + (if (a.pierce_point) @as(f32, 0) else circle[2]);
                if (b.pos.add(b.offset(world.collisionAxis(b.layer).*, circle)).sub(self.pos).len2() <= radius * radius) return 0;
            }
            return null;
        }
        const dx = @as(f64, b.pos.x) - self.pos.x;
        const dy = @as(f64, b.pos.y) - self.pos.y;
        const radius = @as(f64, size) + (if (a.pierce_point) @as(f32, 0) else layer.radius);
        return if (dx * dx + dy * dy <= radius * radius) 0 else null;
    }

    pub const Event = enum { contact, progress, exhaust, expire, blocker };

    pub fn trigger(self: *Shot, world: *World, event: Event, enemy: ?Bloon, damaging: bool) anyerror!void {
        const a = world.attack(self.attack);
        for (a.triggers, 0..) |t, index| {
            switch (t.kind) {
                .contact => if (event != .contact) continue,
                .damage => if (event != .contact or !damaging) continue,
                .exhaust_pierce => if (event != .contact or enemy == null) continue,
                .exhaust_fraction => {
                    if (event == .progress) {
                        const lost = 1 - self.pierce / a.pierce;
                        const elapsed = @as(f32, @floatFromInt(self.elapsed)) / @as(f32, @floatFromInt(a.lifetime));
                        if (lost < t.pierce_fraction and (t.duration_fraction < 0 or elapsed < t.duration_fraction)) continue;
                    } else if (event != .exhaust) continue;
                },
                .expire => if (event != .expire) continue,
                .scatter_exhaust => {
                    if (event == .exhaust and world.active) try self.trackBurst(world, t);
                    continue;
                },
                .scatter => {
                    if (event != .expire) continue;
                    try @import("../towers/supply.zig").segments(world, &world.scatter, self.pos, t.track_range, null);
                    const spots = &world.scatter;
                    for (0..@min(t.count, spots.items.len)) |_| {
                        const next = world.rng.between(0, @intCast(spots.items.len - 1));
                        const spot = spots.orderedRemove(next);
                        const request = Emission{ .weapon = self.weapon, .attack = t.child, .pos = spot.pos, .height = spot.height };
                        try request.release(world);
                    }
                    continue;
                },
                .blocker => if (event != .blocker) continue,
                // DestroyWhenCollidingWith.Process (fde5e0) observes
                // the current hit list, including any periodic clear.
                .cluster => if (event != .progress or self.hits.items.len < t.minimum) continue,
                .interval => if (event != .progress or self.elapsed < t.cooldown) continue,
                .grow => if (event != .blocker and event != .exhaust) continue,
            }
            if (self.events.len == 0) {
                self.events = try world.alloc.alloc(model.EventState, a.triggers.len);
                @memset(self.events, .{});
            }
            const state = &self.events[index];
            if (state.count >= t.count or self.elapsed < state.ready or
                @rem(@abs(@trunc(a.pierce) - @trunc(self.pierce)), @as(f32, @floatFromInt(t.every))) != 0) continue;
            var target = [_]u32{0};
            if (t.search_range > 0 and lightning.find(world, self, t.search_range, false, &target) == 0) continue;
            state.count += 1;
            state.ready = self.elapsed +| t.cooldown;
            if (t.rail_split) |q| {
                if (event != .exhaust or self.pierce <= 0) try @import("../towers/magus.zig").split(world, self, t, q);
                continue;
            }
            // CreateProjectileOnExhaustPierce.Collide (fc9fc0) expires
            // the parent at the emission limit, independent of pierce.
            if (t.destroy and state.count == t.count) self.pierce = 0;
            // CreateProjectileOnContact.Collide (fc89d0) copies the full
            // position from the live victim or falls back to the parent.
            const at_enemy = t.at_bloon and enemy != null and enemy.?.hp != 0;
            var p = if (at_enemy) enemy.?.pos else self.pos;
            var spawn_z = if (at_enemy) enemy.?.height(world) else self.height;
            // CheckFraction (fc9470) passes the parent's entire Target to
            // the child emission, independently of its collision filter.
            const ref = self.motion.emission_target;
            if (t.kind == .exhaust_fraction and ref.id != 0) spawn_z = @max(spawn_z, ref.surface(world));
            if (t.scatter_radius > 0) p = p.add(Vec.randomOffset(&world.rng, t.scatter_radius));
            if (t.target_position) {
                if (world.indexOf(self.target)) |found| p = world.bloons.items[found].pos.add(self.motion.offset);
            }
            if (t.direct_contact and enemy != null) target[0] = enemy.?.id;
            // Vector2.get_Rotation (1285b20) converts the single-precision
            // bearing to degrees before the child emission builds its arc.
            const child = world.attack(t.child);
            // ArcEmission.GetDirection (f27180) defaults to the firing
            // attack's current rotation. useProjectileRotation selects
            // the parent projectile instead.
            const bearing: f32 = if (t.direct_contact and enemy != null)
                enemy.?.pos.sub(p).rotation()
            else if (t.rotation or child.projectile_fan != null)
                self.dir.rotation()
            else if (child.arc_step != 0 and self.weapon < world.cycles.len)
                world.cycles[self.weapon].heading
            else
                0;
            if ((child.bound != null or (child.only_target and a.follow_target)) and world.indexOf(self.target) != null) target[0] = self.target;
            if (t.kind == .grow and event == .blocker) p = p.sub(self.dir.scaled(a.blocker * 3));
            var radius = child.radius;
            var pierce = child.pierce;
            if (t.growth) |growth| {
                // CreateDistanceProjectileOnExhaustFraction.CheckFraction
                // (fc38a0) samples the current target from the emitting
                // tower, independently of where the projectile landed.
                const source = world.data.weapons[self.weapon];
                const goal = if (ref.live(world)) |j| world.bloons.items[j].pos.add(self.motion.offset) else self.motion.end;
                const distance = @sqrt(source.pos.sub(goal).len2());
                const count = if (source.sold) 0 else @trunc(std.math.clamp(distance / growth[0], 0, distance));
                pierce += count * growth[1];
                radius += count * growth[2];
            }
            const rolls = try world.rolls(child);
            for (0..child.count) |i| {
                const roll = if (rolls.len != 0) rolls[i] else emission.Roll{};
                var shot = Shot{
                    .id = world.next_shot,
                    .weapon = self.weapon,
                    .attack = t.child,
                    .target = target[0],
                    .pos = p.add(roll.pos),
                    .origin = p,
                    // ProjectileZeroRotation.OnEmit resets the display transform.
                    // TravelStrait.Process reads Direction independently.
                    .dir = emission.direction(child, roll, bearing, @intCast(i)),
                    .ttl = child.duration(&world.rng),
                    .pierce = pierce,
                    .step = child.step * roll.speed,
                    .radius = radius,
                    .height = spawn_z,
                    .motion = .{ .force_pool = self.motion.force_pool, .allow_first = target[0] == 0 and (child.bound orelse false) },
                };
                if (t.kind == .grow) {
                    // TravelStrait expires before ScaleProjectileOverTime
                    // advances its own clock. CreateBonusProjectile (fffa00)
                    // uses the completed scale steps for both child bases.
                    const completed = if (self.ttl == 0 and self.step != 0) self.elapsed -| 1 else self.elapsed;
                    if (child.size_growth) |growth| shot.motion.size_base =
                        @min(growth[1], a.scale(completed, self.motion.size_base));
                    if (child.damage_growth) |growth| shot.motion.damage_base =
                        @as(f32, @floatFromInt(completed)) * growth[2] / 60;
                }
                world.next_shot += 1;
                shot.inherit_camo = self.inherit_camo;
                if (t.kind == .contact and enemy != null) shot.retainTarget(child, .capture(&enemy.?, world));
                if (t.kind == .exhaust_fraction) shot.retainTarget(child, ref);
                if (child.line) |line| {
                    var beam = @import("line.zig").State{};
                    try beam.emit(world, line, &shot, p, p.add(shot.dir.scaled(400)));
                    continue;
                }
                if (t.collide_target) {
                    if (world.indexOf(self.target)) |id| {
                        if (shot.allows(world, &world.bloons.items[id], child))
                            try @import("damage.zig").strike(world, &shot, id);
                        if (shot.pierce == 0) continue;
                    }
                }
                if (t.kind == .damage) {
                    // EmitOnDamage.Collide (fe17a0) appends to collidedWith.
                    // SpawnChildren (1362320) retains the source lineage.
                    if (enemy) |victim| try shot.remember(world.alloc, victim.id);
                }
                if (t.pass_hits) try shot.hits.appendSlice(world.alloc, self.hits.items);
                try world.queueShot(shot);
            }
        }
    }

    // GeneratePoints (fcfb70) shuffles once. GetTarget (fd0200)
    // wraps to the first segment when there are more shots than sites.
    fn trackBurst(self: *Shot, w: *World, t: model.Trigger) !void {
        const spots = try @import("../towers/supply.zig").shuffled(w, self.pos, t.track_range);
        if (spots.len == 0) return;
        if (t.count > model.max_entities) return error.TooManyProjectiles;
        const launch = Emission{ .weapon = self.weapon, .attack = t.child, .pos = self.pos, .height = self.height };
        for (0..t.count) |j| {
            const point = spots[j % spots.len];
            const first = w.created.items.len;
            try launch.release(w);
            if (w.attack(t.child).arrival) |arrival| for (w.created.items[first..]) |*child| {
                arrival.initialize(child, point.pos, point.height);
            };
        }
    }

    fn cooling(self: *const Shot, a: *const model.Attack, all: bool) bool {
        if (self.events.len == 0) return false;
        // CreateProjectileOnExhaustPierce.Collide and Process (fc9fc0,
        // fca810) set the whole projectile's collision flag. A sibling
        // blocker callback cannot re-enable it. A one-frame minimum
        // leaves collision enabled even during the initial pass.
        if (self.events.len != a.triggers.len) return false;
        var ready = false;
        for (self.events, a.triggers) |state, rule| {
            if (rule.kind == .exhaust_pierce) {
                if (rule.cooldown > 1 and state.ready > self.elapsed) return true;
            } else if (state.ready > self.elapsed) {
                if (!all) return true;
                continue;
            }
            ready = true;
        }
        if (ready) return false;
        return all;
    }

    fn rejectContact(self: *const Shot, world: *World, a: *const model.Attack, b: *const Bloon) ?Rejection {
        if (self.rejection(world, b, a)) |reason| return reason;
        if (a.collision_sight and !world.data.terrain.clear(self.pos, self.height, b.pos)) return .sight;
        // FilterWithChance.FilterBloon (f32240) uses syncedRandom.
        if (a.collision.chance) |chance| if (world.rng.double() >= chance) return .chance;
        return null;
    }

    fn hit(self: *Shot, world: *World, a: *const model.Attack, i: usize) !bool {
        // CollideBloon (fb0f30) clears the timestamp at BeginCollision,
        // before immunity or damage can consume pierce.
        self.last_collision_check = 0;
        try damage.strike(world, self, i);
        return self.pierce != 0 and !self.cooling(a, false) and
            !(a.contact_delay > 0 and self.motion.last_contact == world.tick);
    }

    // HasValidBloonCollision (fb2770) uses simulation time, including
    // for the first check after Attatched (fb0720) sets the clock to zero.
    fn collisionDue(self: *Shot, tick: u32, interval: u32) bool {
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

    fn collide(self: *Shot, world: *World, a: *const model.Attack) !void {
        const size = self.radius * a.scale(self.elapsed + 1, self.motion.size_base);
        {
            // CollideBloons (fb1290) advances the iterator only while
            // CollideBloon permits. Failed pierce cannot consume more RNG.
            // FilterOutTag.CantTargetMoab (f31160) also narrows the grid
            // search, before the per-contact filters are evaluated.
            const excludes_moabs = a.collision.moab == false or (a.collision.moab != true and a.collision.exclude & world.moab_tag != 0);
            var contacts = world.collisions.query(self.pos, size, excludes_moabs, a.pierce_point);
            while (contacts.candidate()) |i| {
                // An inactive pooled object can become a live child during
                // this pass, before the old grid is refilled.
                if (i >= world.bloons.items.len) continue;
                const b = &world.bloons.items[i];
                const layer = &world.data.layers[b.layer];
                const reason: ?Rejection = if (b.hp == 0) .dead else if (b.invulnerable) .invulnerable else if (!contacts.matches(b.pos, layer.radius, layer.circles, world.collisionAxis(b.layer).*)) .distance else self.rejectContact(world, a, b);
                if (world.events != null) world.record(.candidate, self, null, i, contacts.bucket, reason);
                if (reason != null) continue;
                const more = try self.hit(world, a, i);
                if (world.events != null) world.record(.resolved, self, null, i, contacts.bucket, null);
                if (!more) break;
            }
        }
        if (self.pierce == 0 or a.ignore_blockers or a.rebound != null) return;
        const terrain = world.data.terrain;
        if (world.blockers.stops(terrain.circles, self.pos, self.height, a.blocker)) {
            try self.trigger(world, .contact, null, false);
            try self.trigger(world, .blocker, null, false);
            self.pierce = 0;
        }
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

    pub fn checkCollisions(self: *Shot, world: *World) !void {
        if (self.motion.spirit) |link| {
            if (!@import("../towers/heroes/corvus.zig").sync(world, self, link)) {
                self.ttl = 0;
                return;
            }
            if (@import("../towers/heroes/corvus.zig").paused(world, self)) return;
        }
        if (self.motion.hook) |*hook| {
            _ = try hook.advance(world, self);
            return;
        }
        const a = world.attack(self.attack);
        if (a.chip_map and self.elapsed == 0) if (world.map_power) |s| s.hit(world, self);
        if (a.missile) |q| {
            _ = try self.motion.missile.advance(world, self, q);
            return;
        }
        const ally = if (self.motion.ally == 0) null else @import("../towers/mixture.zig").find(world, self.motion.ally);
        if (self.motion.ally != 0 and ally == null) {
            self.ttl = 0;
            return;
        }
        if (a.owner_required and world.data.weapons[self.weapon].sold or a.scale(self.elapsed + 1, self.motion.size_base) <= 0) {
            self.ttl = 0;
            return;
        }
        if (self.elapsed > 0) {
            if (a.clear_on_exit) {
                var kept: usize = 0;
                for (self.hits.items) |id| {
                    const i = world.indexOf(id) orelse continue;
                    if (self.contact(world, &world.bloons.items[i], a) == null) continue;
                    self.hits.items[kept] = id;
                    kept += 1;
                }
                self.hits.items.len = kept;
            }
        }
        if (self.carrier) |host| {
            const b = carrierBloon(world, host) orelse {
                self.ttl = 0;
                return;
            };
            if (!self.hasHit(b.id)) try self.remember(world.alloc, b.id);
        }
        if (a.bounce) |bounce| {
            if (self.motion.bounce_due) |due| {
                if (((a.instant and !a.at_target) or bounce.delay == 0) and self.elapsed >= due) {
                    if (bounce.select(self, world, a.instant)) |i| {
                        if (a.instant) {
                            self.pos = world.bloons.items[i].pos;
                            try damage.strike(world, self, i);
                        }
                    }
                }
            }
        }
        if (a.instant and a.at_target and a.only_target and a.bounce == null and self.hasHit(self.target)) {
            self.travel_due = true;
            return;
        }
        if (a.instant) {
            // InstantDamageEmission.Process (f33bc0) delivers just the
            // last direct hit. Other pellets can miss when a target leaks.
            // They remain in the collision factory until Age expires.

            // RetargetOnContact.Retarget (ffdfe0) changes the target
            // without applying damage. Instant moves after collisions, so
            // a distant target first becomes hittable on the next turn.
            const hop = a.at_target and self.motion.bounces > 0 and a.bounce != null and a.bounce.?.delay != 0;
            if (a.bounce == null or self.elapsed == 0 or (hop and self.pierce > 0 and !self.hasHit(self.target))) try self.collide(world, a);
            const pending = hop and self.pierce > 0 and !self.hasHit(self.target) and world.indexOf(self.target) != null;
            if (a.bounce != null and (self.motion.bounce_due != null or pending) and a.at_target) {
                self.travel_due = true;
                return;
            }
            self.elapsed += 1;
            self.ttl = if (a.bounce != null and self.motion.bounce_due == null) 0 else self.ttl - 1;
            return;
        }
        if (a.line != null) {
            self.elapsed += 1;
            self.ttl -|= 1;
            return;
        }
        if (a.lightning != null) {
            self.travel_due = true;
            return;
        }
        if (a.multi_instant > 0 or a.follow_target) {
            if (world.indexOf(self.target)) |i| {
                const host = world.bloons.items[i];
                self.pos = host.pos;
                self.height = host.height(world);
            }
        }
        // CarryBloon.Process (fbeb30) pushes the tracked bloon each
        // update, independently of the projectile's own reverse motion.
        if (a.carry) |q| if (self.motion.carried != 0) {
            if (world.indexOf(self.motion.carried)) |i| {
                const b = &world.bloons.items[i];
                @import("impact.zig").move(world, b, world.data.layers[b.layer].radius, q.step);
            }
        };
        if (a.trance != null) @import("../towers/heroes/trance.zig").reposition(world, self);
        const waiting = if (a.frost_tracking) |q| self.elapsed <= q.delay else false;
        const blocked = waiting or a.mine_delay != 0 and @import("../towers/mines.zig").blocked(world, self);
        if (self.pierce > 0 and !blocked and a.collidable and (a.arrival == null or self.motion.landed or a.arrival.?.collide) and
            self.collisionDue(world.tick, a.collision_interval) and !self.cooling(a, true))
            try self.collide(world, a);
        // CollideBloon (fb0f30) calls Exhausted (fb1b00) before returning
        // from collision. Children start at the impact point, before the
        // parent's next TravelStrait.Process or the target's next move.
        if (self.pierce == 0 and !a.keep_empty) {
            if (a.ward) |ward| try ward.place(world, world.data.weapons[self.weapon].owner, self.pos);
            return self.finishStep(world, a);
        }
        self.travel_due = true;
    }

    pub fn travel(self: *Shot, world: *World) !void {
        self.travel_due = false;
        // Lightning.Process runs in registration order. A target spawned
        // before the bolt has already moved when its position is sampled.
        if (world.attack(self.attack).lightning) |rule| {
            try lightning.advance(world, self, rule);
            self.elapsed += 1;
            self.ttl -|= 1;
            return;
        }
        // CarryProjectile.Process (1320b70) follows the host in process
        // order, after the collision pass has used the previous position.
        if (self.carrier) |host| {
            const b = carrierBloon(world, host) orelse {
                self.ttl = 0;
                return;
            };
            self.pos = b.pos;
            self.height = b.height(world);
        }
        const a = world.attack(self.attack);
        // Instant.Process (fe79d0) follows the victim after its movement
        // turn, even while RetargetOnContact is waiting for the next hop.
        if (a.instant and a.at_target and a.bounce != null) {
            if (world.indexOf(self.target)) |i| {
                const target = world.bloons.items[i];
                self.pos = target.pos;
                self.height = target.height(world);
            } else if (self.motion.bounces != 0) {
                self.pos = self.motion.end;
                self.height = self.motion.end_z;
            }
            self.motion.end = self.pos;
            self.motion.end_z = self.height;
            // RetargetOnContact.Process (ffdf80) runs after Instant.
            // Check simulation time even on the first delayed hop, since
            // the creation tick may have had no movement callback.
            if (self.motion.bounce_due) |due| {
                const bounce = a.bounce.?;
                if (bounce.delay != 0 and world.tick >= due) {
                    if (bounce.select(self, world, true)) |i| {
                        // Instant.SetTarget (fe8060) caches the endpoint
                        // even if the target leaks before the next move.
                        const target = world.bloons.items[i];
                        self.motion.end = target.pos;
                        self.motion.end_z = target.height(world);
                    }
                }
            }
            self.elapsed += 1;
            self.ttl -|= 1;
            return;
        }
        // RetargetOnContact.Process (ffdf80) runs before TravelStrait
        // and after older bloons move. Contact this tick can reset the
        // deadline before this turn (ffde40).
        if (a.bounce) |bounce| if (self.motion.bounce_due) |due| {
            if (bounce.delay != 0 and self.elapsed >= due) {
                _ = bounce.select(self, world, false);
                if (self.pierce == 0) return self.finishStep(world, a);
            }
        };
        // Instant.Process (fe79d0) uses Target.Position, which includes
        // the selected collision circle. A fixed target is sampled once.
        if (a.instantWrapper()) |instant| {
            if (!instant.fixed or self.elapsed == 0) {
                if (world.indexOf(self.target)) |i| {
                    const target = world.bloons.items[i];
                    self.motion.end = target.pos.add(self.motion.offset);
                    self.motion.end_z = target.height(world);
                } else if (instant.expire and self.target != 0) {
                    self.ttl = 0;
                    return self.finishStep(world, a);
                }
                self.pos = self.motion.end;
                if (!instant.ignore_z) self.height = self.motion.end_z;
            }
        } else if (a.at_target and a.only_target and a.arrival == null) {
            if (world.indexOf(self.target)) |i| {
                const target = world.bloons.items[i];
                self.pos = target.pos.add(self.motion.offset);
                self.height = target.height(world);
            } else {
                self.ttl = 0;
                return;
            }
        }
        // Instant.Process (fe79d0) first sets a fixed track position
        // on the projectile's own turn, after its initial collision pass.
        if (self.elapsed == 0 and (a.dispersion != null or (a.at_target and a.supply != null)) and a.arrival == null) {
            self.pos = self.motion.end;
            self.height = self.motion.end_z;
        }
        self.elapsed += 1;
        // RefreshPierce.Process (ffb340) and ClearHitBloons.Process
        // (fc25a0) run after this tick's collisions. The new pierce
        // is already visible to the frame observer before the next scan.
        if (a.refresh > 0 and self.elapsed % a.refresh == 0) self.pierce = a.pierce;
        if (a.clear > 0 and self.elapsed % a.clear == 0) self.hits.clearRetainingCapacity();
        if (self.motion.shard) |key| @import("../towers/frost.zig").orbit(world, self, key) else if (a.frost_tracking) |q| q.advance(world, self, a) else self.motion.advance(self, world, a);
        if (world.map_actor) |s| if (s.active == self.id) s.track(world, self);
        self.ttl -= 1;
        if (self.ttl == 0 and self.motion.ally != 0 and a.mixture != null) {
            if (@import("../towers/mixture.zig").find(world, self.motion.ally)) |ally|
                ally.receive(a.mixture.?, world.data.weapons[self.weapon].owner);
        }
        if (a.ward) |ward| {
            if (self.ttl == 0 or self.pierce == 0) try ward.place(world, world.data.weapons[self.weapon].owner, self.pos);
        }
        if (self.ttl == 0 and a.sentries.len != 0) try @import("../towers/sentry.zig").Unit.create(world, self);
        if (a.pool) |pool| {
            if (self.elapsed == pool.age and self.pierce != 0) {
                if ((self.hits.items.len != 0 and !self.motion.force_pool) or pool.extra == 0) {
                    self.ttl = 0;
                } else {
                    self.ttl = pool.extra;
                    self.pierce = pool.pierce;
                    self.radius = pool.radius;
                }
            }
        }
        try self.finishStep(world, a);
    }

    fn finishStep(self: *Shot, world: *World, a: *const model.Attack) !void {
        if (a.heat_buff) |buff| {
            if (self.ttl == 0 or (self.pierce == 0 and !a.keep_empty)) try @import("../towers/abilities/heat.zig").Pulse.send(world, self.weapon, self.radius, buff);
        }
        if (a.sky.len != 0 and (self.ttl == 0 or self.pierce == 0)) try @import("../towers/sky.zig").exhausted(world, self, a);
        if (a.triggers.len != 0) {
            if (self.ttl == 0 or (self.pierce == 0 and !a.keep_empty)) {
                if (self.ttl == 0 and self.pierce != 0) try self.trigger(world, .expire, null, false);
                try self.trigger(world, .exhaust, null, false);
            } else try self.trigger(world, .progress, null, false);
        }
    }
};

test "a blocker callback cannot re-enable pierce collisions during cooldown" {
    const on_pierce = model.Trigger{
        .kind = .exhaust_pierce,
        .child = 0,
        .at_bloon = false,
        .pass_hits = false,
        .every = 1,
        .count = 9,
        .cooldown = 2,
        .rotation = false,
        .pierce_fraction = 0,
        .duration_fraction = 0,
        .target_position = false,
    };
    var rules = [_]model.Trigger{ on_pierce, on_pierce };
    rules[1].kind = .blocker;
    rules[1].cooldown = 0;
    const a = model.Attack{ .step = 1, .lifetime = 30, .damage = 1, .pierce = 8, .radius = 1, .period = 30, .reach = 10, .camo = false, .sees_camo = false, .triggers = &rules };
    var states = [_]model.EventState{ .{ .ready = 4, .count = 1 }, .{} };
    var shot = Shot{ .id = 1, .weapon = 0, .attack = 0, .pos = .{}, .origin = .{}, .step = 1, .dir = .{}, .radius = 1, .pierce = 7, .height = 0, .ttl = 28, .elapsed = 2, .events = &states };
    try std.testing.expect(shot.cooling(&a, false));
    shot.elapsed = 3;
    try std.testing.expect(shot.cooling(&a, true));
    shot.elapsed = 4;
    try std.testing.expect(!shot.cooling(&a, true));
    rules[0].cooldown = 1;
    shot.elapsed = 3;
    try std.testing.expect(!shot.cooling(&a, false));
}
