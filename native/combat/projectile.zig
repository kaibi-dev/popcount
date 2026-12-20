//! Projectiles see the collision grid before their travel behaviors run.
const std = @import("std");
const flight = @import("flight.zig");
const geometry = @import("../bloons/geometry.zig");
const track = @import("../core/track.zig");
const Vec = track.Vec;
const model = @import("../catalog/model.zig");
const damage = @import("damage.zig");
const lightning = @import("lightning.zig");
const emission = @import("emission.zig");
const Rejection = @import("../sim/events.zig").Rejection;
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
pub const Contact = @import("../sim/state/projectile.zig").Contact;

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
                .dir = if (a.value(.zero_rotation)) .{ .y = 1 } else Vec.forward(angle),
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

pub const Shot = @import("../sim/state/projectile.zig").Shot;

pub fn allows(self: *const Shot, world: *const World, b: *const Bloon, a: *const model.Attack) bool {
    return rejection(self, world, b, a) == null;
}

fn rejection(self: *const Shot, world: *const World, b: *const Bloon, a: *const model.Attack) ?Rejection {
    if (world.tick -| self.motion.last_contact < a.contact_delay) return .delay;
    if (b.hp == 0 or b.invulnerable or self.hasHit(b.id)) return .history;
    if (a.get(.seek)) |seek| if (seek.delay > 0) {
        if (self.elapsed + 1 < seek.delay or (self.target != 0 and b.id != self.target)) return .tracking;
    };
    if (a.has(.bound) and self.target != b.id and !self.motion.allow_first) return .bound;
    const layer = world.data.layers[b.layer];
    if (layer.camo and !b.revealed and !(a.sees_camo or self.inherit_camo)) return .camo;
    if (!@import("eval.zig").allows(a.collision, layer, b, world)) return .filter;
    if (self.pierce < a.cost(layer, true)) return .pierce;
    if (a.get(.carry)) |q| if (self.motion.carried == 0 and layer.tags & q.targets == 0) return .carry;
    if (a.get(.capture)) |c| if (layer.tags & c.ignore != 0) return .capture;
    if (a.collision.cone > 0 and (@abs(self.dir.angleTo(b.pos.sub(self.pos))) <= a.collision.cone * 0.5) != a.collision.inside) return .cone;
    // FilterAllExceptTarget.FilterBloon (e156e0) requires both a
    // valid target and the same object ID. Losing it never opens
    // collision to a nearby bloon. Dead and invulnerable fail above.
    if (a.only_target and (self.target == 0 or b.id != self.target)) return .target;
    return null;
}

fn contact(self: *const Shot, world: *const World, b: *const Bloon, a: *const model.Attack) ?f64 {
    const layer = world.data.layers[b.layer];
    if (layer.circles.len != 0) {
        for (layer.circles) |circle| {
            const radius = self.radius + (if (a.pierce_point) @as(f32, 0) else circle[2]);
            if (b.pos.add(b.offset(world.collisionAxis(b.layer).*, circle)).sub(self.pos).len2() <= radius * radius) return 0;
        }
        return null;
    }
    const dx = @as(f64, b.pos.x) - self.pos.x;
    const dy = @as(f64, b.pos.y) - self.pos.y;
    const radius = @as(f64, self.radius) + (if (a.pierce_point) @as(f32, 0) else layer.radius);
    return if (dx * dx + dy * dy <= radius * radius) 0 else null;
}

pub fn trigger(self: *Shot, world: *World, event: Shot.Event, enemy: ?Bloon, damaging: bool) anyerror!void {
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
                if (event == .exhaust and world.active) try trackBurst(self, world, t);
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
            // Projectile.CollideBloon (fb0f30) records only direct layer
            // contacts. The sibling copies in hits prevent double damage
            // but do not count toward DestroyWhenCollidingWith (fde5e0).
            .cluster => if (event != .progress and (event != .contact or enemy == null)) continue,
            .interval => if (event != .progress or self.elapsed < t.cooldown) continue,
            .grow => if (event != .blocker and event != .exhaust) continue,
        }
        // RetargetOnContact (ffdfe0) can expire a Rosalia grenade
        // between its initial explosion and the rotated cluster fan.
        if (t.rotation and self.ttl == 0 and a.has(.bounce) and a.get(.bounce).?.expire and std.mem.eql(u8, a.projectile_name, "ProjectileModel_GrenadeProjectile")) continue;
        if (self.events.len == 0) {
            self.events = try world.alloc.alloc(model.EventState, a.triggers.len);
            @memset(self.events, .{});
        }
        const state = &self.events[index];
        if (t.kind == .cluster) {
            if (event == .contact) {
                state.count += 1;
                continue;
            }
            if (state.count < t.minimum) continue;
            state.count = 0;
        }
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
        var spawn_z = if (at_enemy) geometry.height(&enemy.?, world) else self.height;
        // CreateProjectileOnExhaustPierce (fc9fc0) passes the victim
        // to BaseEmit (f2dd80) even when keeping the parent's XY.
        if ((t.kind == .exhaust_pierce or (a.has(.lightning) and t.kind == .contact)) and enemy != null) {
            spawn_z = @max(spawn_z, geometry.height(&enemy.?, world) - world.data.layers[enemy.?.layer].heightOffset());
        }
        // CheckFraction (fc9470) passes the parent's entire Target to
        // the child emission, independently of its collision filter.
        const ref = self.motion.emission_target;
        if (t.kind == .exhaust_fraction and ref.id != 0) spawn_z = @max(spawn_z, flight.surface(ref, world));
        if (t.scatter_radius > 0) p = p.add(Vec.randomOffset(&world.rng, t.scatter_radius));
        if (t.target_position) {
            if (world.indexOf(self.target)) |found| {
                const b = &world.bloons.items[found];
                p = b.pos.add(self.motion.offset);
                spawn_z = geometry.height(b, world);
            } else if (a.instantWrapper() != null) {
                p = self.origin;
                spawn_z = self.motion.start_z;
            }
        }
        if (t.direct_contact and enemy != null) target[0] = enemy.?.id;
        // Vector2.get_Rotation (1285b20) converts the single-precision
        // bearing to degrees before the child emission builds its arc.
        const child = world.attack(t.child);
        // CreateProjectileOnContact (fc89d0) passes the contacted
        // bloon even when the bolt originates at the parent shot.
        if (child.has(.lightning) and t.kind == .exhaust_pierce and t.search_range == 0) {
            if (enemy) |b| target[0] = b.id;
        }
        // ArcEmission.GetDirection (f27180) defaults to the firing
        // attack's current rotation. useProjectileRotation selects
        // the parent projectile instead.
        const bearing: f32 = if (t.direct_contact and enemy != null)
            enemy.?.pos.sub(p).rotation()
        else if (t.rotation or child.has(.projectile_fan) or (t.growth != null and @import("../towers/sky.zig").windBurst(child)))
            self.dir.rotation()
            // A single stationary explosion also retains the attack heading.
            // ReflectProjectile (1376630) checks Direction even at zero speed.
        else if ((child.arc_step != 0 or child.step == 0) and self.weapon < world.cycles.len) blk: {
            const weapon = world.data.weapons[self.weapon];
            const source = world.attack(weapon.attack);
            if (source.mount == 0 and !std.mem.eql(u8, source.attack_name, "AttackModel_FlashBombAttack_")) break :blk world.cycles[self.weapon].heading;
            const main = @import("../towers/abilities/casting.zig").primary(world.data.weapons, weapon.owner) orelse self.weapon;
            break :blk world.cycles[main].heading + source.mount;
        } else 0;
        // CreateProjectileOnExpire.Expired (fca970) forwards the parent
        // bloon even when the child spawns at the projectile's position.
        const inherit = child.has(.bound) or (child.only_target and (a.follow_target or event == .expire));
        if (t.kind == .exhaust_fraction and child.has(.bound)) {
            // CheckFraction (fc9470) forwards the original Target. Only a
            // null reference permits CollideOnlyWithTarget.FilterCollision
            // (fc2bd0) to choose a first contact, even if the target died.
            target[0] = ref.id;
        } else if (inherit) {
            // Expired (fca970) calls Target.set_bloon on the original
            // object. A recycled target gets its new ID at this point.
            // A reserved spawn already owns its slot before its HP is
            // published. Collision checks the new ID on the next pass.
            const live = if (!a.follow_target)
                world.indexOf(self.target)
            else if (ref.slot) |slot|
                world.factory.actor(slot, world.bloons.items.len)
            else
                world.indexOf(ref.id);
            if (live) |i| target[0] = world.bloons.items[i].id;
        }
        // CreateProjectileOnContact (fc89d0) gives the seeker its
        // initial target before TrackTarget.Process searches again.
        if (child.has(.seek) and t.kind == .contact and enemy != null) target[0] = enemy.?.id;
        if (t.kind == .grow and event == .blocker) p = p.sub(self.dir.scaled(a.blocker * 3));
        var radius = child.radius;
        var pierce = child.pierce;
        // PierceMutator.Mutate (10bb9a0) walks every descendant, including
        // both the expiry and exhaustion payloads of FrozenRemains.
        if (self.motion.pierce_grant) if (world.data.weapons[self.weapon].sky) |cfg| {
            pierce = @import("../towers/sky.zig").boostedPierce(pierce, cfg);
        };
        if (t.growth) |growth| {
            // CreateDistanceProjectileOnExhaustFraction.CheckFraction
            // (fc38a0) samples the current target from the emitting
            // tower, independently of where the projectile landed.
            const source = world.data.weapons[self.weapon];
            const goal = if (flight.live(ref, world)) |j| world.bloons.items[j].pos.add(self.motion.offset) else self.motion.end;
            // CheckFraction (fc38a0) resolves the emitter only when the
            // pooled behavior has no tower from an earlier emission.
            const origin = world.shot_factory.growth.origin(self.id, source.pos);
            const distance = @sqrt(origin.sub(goal).len2());
            const count = if (source.sold) 0 else @trunc(std.math.clamp(distance / growth[0], 0, distance));
            pierce += count * growth[1];
            radius += count * growth[2];
        }
        const rolls = try world.rolls(child, null);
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
                .motion = .{ .winter_bonus = self.motion.winter_bonus, .pierce_grant = self.motion.pierce_grant, .force_pool = self.motion.force_pool, .allow_first = target[0] == 0 and (child.get(.bound) orelse false) },
            };
            if (t.kind == .grow) {
                // TravelStrait expires before ScaleProjectileOverTime
                // advances its own clock. CreateBonusProjectile (fffa00)
                // uses the completed scale steps for both child bases.
                const completed = if (self.ttl == 0 and self.step != 0) self.elapsed -| 1 else self.elapsed;
                if (child.get(.size_growth)) |growth| shot.motion.size_base =
                    @min(growth[1], a.scale(completed, self.motion.size_base));
                if (child.get(.damage_growth)) |growth| shot.motion.damage_base =
                    @as(f32, @floatFromInt(completed)) * growth[2] / 60;
            }
            world.next_shot += 1;
            shot.inherit_camo = self.inherit_camo;
            if (t.kind == .contact and enemy != null) shot.retainTarget(child, flight.capture(&enemy.?, world));
            if (t.kind == .exhaust_fraction and child.triggers.len != 0) {
                // BaseEmit (f2dd80) samples the target again for each
                // generation, including its current layer elevation.
                const fresh = if (flight.live(ref, world)) |j| flight.capture(&world.bloons.items[j], world) else ref;
                shot.retainTarget(child, fresh);
            }
            if (child.get(.line)) |line| {
                var beam = @import("line.zig").State{};
                try @import("line.zig").emit(&beam, world, line, &shot, p, p.add(shot.dir.scaled(400)));
                continue;
            }
            if (t.collide_target) {
                if (world.indexOf(self.target)) |id| {
                    if (allows(&shot, world, &world.bloons.items[id], child))
                        try damage.strike(world, &shot, id);
                    if (shot.pierce == 0) continue;
                }
            }
            if (t.kind == .damage) {
                // EmitOnDamage.Collide (fe17a0) appends to collidedWith.
                // SpawnChildren (1362320) retains the source lineage.
                if (enemy) |victim| try shot.remember(world.alloc, victim.id);
            }
            if (t.pass_hits and !child.has(.lightning)) try shot.hits.appendSlice(world.alloc, self.hits.items);
            // CreateProjectileOnExpire (fca970) and CheckFraction
            // (fc9470) release the pickup at the live projectile position.
            if (t.kind == .expire or t.kind == .exhaust_fraction) for (world.economy.pickups.items) |*pickup| {
                const delivery = if (pickup.drop) |*d| d else continue;
                const link = if (pickup.projectile) |*q| q else continue;
                if (link.id != self.id) continue;
                delivery.wait = 0;
                link.* = .{ .id = shot.id, .model = .{ .name = child.projectile_name, .pierce = child.pierce } };
                pickup.pos = shot.pos;
                pickup.end = shot.pos;
                break;
            };
            try world.queueShot(shot);
        }
    }
}

// GeneratePoints (fcfb70) shuffles once. GetTarget (fd0200)
// wraps to the first segment when there are more shots than sites.
fn trackBurst(self: *Shot, w: *World, t: model.Trigger) !void {
    const spots = self.scatter orelse try @import("../towers/supply.zig").scatterTargets(w, t.track_range);
    if (spots.len == 0) return;
    if (t.count > model.max_entities) return error.TooManyProjectiles;
    const launch = Emission{ .weapon = self.weapon, .attack = t.child, .pos = self.pos, .height = self.height };
    for (0..t.count) |j| {
        const point = spots[j % spots.len];
        const first = w.created.items.len;
        try launch.release(w);
        if (w.attack(t.child).get(.arrival)) |arrival| for (w.created.items[first..]) |*child| {
            flight.initialize(arrival, child, point.pos, point.height);
        };
    }
}

fn collisionEnabled(self: *const Shot, a: *const model.Attack, clock: u32) bool {
    if (cooling(self, a, true)) return false;
    // ExhaustPierce.Process (fca810) writes the flag after ArriveAtTarget
    // (face00), even in flight. The previous turn's round clock plus one
    // is today's clock. Before the first creation the timestamp is zero.
    if (self.elapsed != 0) for (a.triggers) |rule| {
        if (rule.kind == .exhaust_pierce) return clock >= rule.cooldown;
    };
    const arrival = a.get(.arrival) orelse return true;
    return arrival.collide or self.motion.landed;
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
    if (rejection(self, world, b, a)) |reason| return reason;
    if (a.collision_sight and !world.data.terrain.clear(self.pos, self.height, b.pos)) return .sight;
    // FilterWithChance.FilterBloon (f32240) uses syncedRandom.
    if (a.collision.chance) |chance| if (world.rng.double() >= chance) return .chance;
    return null;
}

fn hit(self: *Shot, world: *World, a: *const model.Attack, i: usize) !bool {
    // CollideBloon (fb0f30) clears the timestamp at BeginCollision,
    // before immunity or damage can consume pierce.
    self.last_collision_check = 0;
    // BeginCollision and EndCollision (12ef400) clear childrenCreatedOut.
    // A later zone entry forwards only the results of damage outside
    // this collision, such as a timed damage delegate (1323da0).
    const id = world.bloons.items[i].id;
    if (world.process_list.track_splits) _ = world.process_list.splits.remove(id);
    try damage.strike(world, self, i);
    if (world.process_list.track_splits) _ = world.process_list.splits.remove(id);
    return self.pierce != 0 and !cooling(self, a, false) and
        !(a.contact_delay > 0 and self.motion.last_contact == world.tick);
}

// CollisionChecker.Process (1271b20) calls CollideMap (fb18f0), then
// Destroy directly. A map hit skips Exhausted and Expired callbacks.
fn collide(self: *Shot, world: *World, a: *const model.Attack) !bool {
    bloons: {
        // CollideBloons (fb1290) advances the iterator only while
        // CollideBloon permits. Failed pierce cannot consume more RNG.
        // FilterOutTag.CantTargetMoab (f31160) also narrows the grid
        // search, before the per-contact filters are evaluated.
        const excludes_moabs = a.collision.moab == false or (a.collision.moab != true and a.collision.exclude & world.moab_tag != 0);
        // Projectile.HasValidBloonCollision (fb2770) uses the last
        // PathManager snapshot, even if an earlier shot split a blimp.
        if (excludes_moabs and world.targets.only_moabs) return false;
        // Path.Process (12af4b0) snapshots camo for PathManager (12abd80).
        // A reveal cannot clear it mid-pass. CollisionChecker (1271b20)
        // still checks map blockers when it skips the bloon grid.
        if (world.targets.only_camo and !a.sees_camo and !self.inherit_camo) break :bloons;
        var contacts = world.collisions.query(self.pos, self.radius, excludes_moabs, a.pierce_point);
        while (contacts.contact(world)) |i| {
            // An inactive pooled object can become a live child during
            // this pass, before the old grid is refilled.
            if (i >= world.bloons.items.len) continue;
            const b = &world.bloons.items[i];
            const layer = &world.data.layers[b.layer];
            const reason: ?Rejection = if (b.hp == 0) .dead else if (b.invulnerable) .invulnerable else if (!contacts.matches(b.pos, layer.radius, layer.circles, world.collisionAxis(b.layer).*)) .distance else contact_check: {
                // CollideBloon (fb0f30) calls PreCollision before
                // IsCollisionValid (fb2dc0) tests the damage filter.
                if (world.resistance != null) try @import("../bloons/bloon.zig").preCollision(b, world, self.id);
                break :contact_check rejectContact(self, world, a, b);
            };
            if (world.events != null) world.record(.candidate, self, null, i, contacts.bucket, reason);
            if (reason != null) continue;
            const more = try hit(self, world, a, i);
            if (world.events != null) world.record(.resolved, self, null, i, contacts.bucket, null);
            if (!more) break;
        }
    }
    if (self.pierce == 0 or a.ignore_blockers or a.has(.rebound)) return false;
    const terrain = world.data.terrain;
    if (world.blockers.stops(terrain.circles, self.pos, self.height, a.blocker)) {
        try trigger(self, world, .contact, null, false);
        try trigger(self, world, .blocker, null, false);
        self.pierce = 0;
        self.ttl = 0;
        return true;
    }
    return false;
}

// Ordinary darts have no pre-contact delegates or expiry callbacks.
// They still use the full collision, damage and hit-history logic.
pub fn straightFlight(a: *const model.Attack) bool {
    return a.behaviors.len == 0 and a.triggers.len == 0 and a.collidable and !a.instant and
        !a.at_target and !a.follow_target and !a.owner_required and a.clear == 0 and a.refresh == 0;
}

pub fn checkCollisions(self: *Shot, world: *World) !void {
    if (self.straight) {
        const a = world.attack(self.attack);
        if (self.pierce > 0 and self.collisionDue(world.tick, a.collision_interval) and try collide(self, world, a)) return;
        if (self.ttl != 0 and self.pierce != 0) self.travel_due = true;
        return;
    }
    return checkSpecial(self, world);
}

fn checkSpecial(self: *Shot, world: *World) !void {
    if (self.motion.spirit) |link| {
        if (!@import("../towers/heroes/corvus.zig").sync(world, self, link)) {
            self.ttl = 0;
            return;
        }
        if (@import("../towers/heroes/corvus.zig").paused(world, self)) return;
    }
    if (self.motion.hook != null) {
        self.travel_due = true;
        return;
    }
    const a = world.attack(self.attack);
    if (a.value(.chip_map) and self.elapsed == 0) if (world.map_power) |s| @import("../maps/map_towers.zig").hit(s, world, self);
    if (a.get(.missile)) |q| {
        if (q.charge != null and self.motion.missile.health == 0 and try collide(self, world, a)) return;
        self.travel_due = true;
        return;
    }
    const ally = if (self.motion.ally == 0) null else @import("../towers/mixture.zig").find(world, self.motion.ally);
    if (self.motion.ally != 0 and ally == null) {
        self.ttl = 0;
        return;
    }
    if (a.owner_required and world.data.weapons[self.weapon].sold) {
        self.ttl = 0;
        return;
    }
    if (self.elapsed > 0) {
        if (a.value(.clear_on_exit)) {
            var kept: usize = 0;
            for (self.hits.items) |id| {
                const i = world.indexOf(id) orelse continue;
                const b = &world.bloons.items[i];
                if (contact(self, world, b, a) == null) {
                    // ClearHitBloonsWhenNoLongerColliding.Process (fc1d90)
                    // retains layer IDs shared by any overlapping descendant.
                    // Sibling IDs in our history are copies of that hit.
                    for (b.ancestors) |parent| {
                        if (std.mem.findScalar(u32, self.hits.items[0..kept], parent) != null) break;
                    } else continue;
                }
                self.hits.items[kept] = id;
                kept += 1;
            }
            self.hits.items.len = kept;
        }
    }
    if (self.carrier) |host| {
        const b = Shot.carrierBloon(world, host) orelse {
            self.ttl = 0;
            return;
        };
        if (!self.hasHit(b.id)) try self.remember(world.alloc, b.id);
    }
    if (a.get(.bounce)) |bounce| {
        if (self.motion.bounce_due) |due| {
            if (((a.instant and !a.at_target) or bounce.delay == 0) and self.elapsed >= due) {
                if (flight.select(bounce, self, world, a.instant)) |i| {
                    if (a.instant) {
                        self.pos = world.bloons.items[i].pos;
                        try damage.strike(world, self, i);
                    }
                }
            }
        }
    }
    if (a.instant and a.at_target and a.only_target and !a.has(.bounce) and self.hasHit(self.target)) {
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
        const hop = a.at_target and self.motion.bounces > 0 and a.has(.bounce) and a.get(.bounce).?.delay != 0;
        if ((!a.has(.bounce) or self.elapsed == 0 or (hop and self.pierce > 0 and !self.hasHit(self.target))) and try collide(self, world, a)) return;
        // A target lost after Retarget leaves Instant at the cached
        // endpoint. With no contact to schedule another hop, Age owns it.
        const pending = hop and self.pierce > 0 and !self.hasHit(self.target);
        if (a.has(.bounce) and (self.motion.bounce_due != null or pending) and a.at_target) {
            self.travel_due = true;
            return;
        }
        self.elapsed += 1;
        self.ttl = if (a.has(.bounce) and self.motion.bounce_due == null) 0 else self.ttl - 1;
        return;
    }
    if (a.has(.line)) {
        self.elapsed += 1;
        self.ttl -|= 1;
        return;
    }
    if (a.has(.lightning)) {
        // LightningRod.TryEmitLightning (feef20) supplies a target, but
        // CollisionChecker.Process (1271b20) still visits collidable
        // bolts before Lightning.Process (ff06d0) hits that target.
        if (a.collidable and self.collisionDue(world.tick, a.collision_interval) and try collide(self, world, a)) return;
        self.travel_due = true;
        return;
    }
    if (a.value(.multi_instant) > 0) {
        if (world.indexOf(self.target)) |i| {
            const host = world.bloons.items[i];
            self.pos = host.pos;
            self.height = geometry.height(&host, world);
        }
    }
    // CarryBloon.Process (fbeb30) pushes the tracked bloon each
    // update, independently of the projectile's own reverse motion.
    if (a.get(.carry)) |q| if (self.motion.carried != 0) {
        if (world.indexOf(self.motion.carried)) |i| {
            const b = &world.bloons.items[i];
            @import("impact.zig").move(world, b, world.data.layers[b.layer].radius, q.step);
        }
    };
    if (a.has(.trance)) @import("../towers/heroes/trance.zig").reposition(world, self);
    const blocked = a.value(.mine_delay) != 0 and @import("../towers/mines.zig").blocked(world, self);
    // Older PCAT 117 exports disabled ward collisions. The single
    // contact can exhaust a ward before its travel timer fires.
    if (self.pierce > 0 and !blocked and (a.collidable or a.has(.ward)) and collisionEnabled(self, a, world.clock) and
        self.collisionDue(world.tick, a.collision_interval) and try collide(self, world, a)) return;
    // CollideBloon (fb0f30) calls Exhausted (fb1b00) before returning
    // from collision. Children start at the impact point, before the
    // parent's next TravelStrait.Process or the target's next move.
    if (self.ttl == 0 or (self.pierce == 0 and !a.value(.keep_empty))) {
        if (a.get(.ward)) |ward| try @import("../towers/abilities/ward.zig").place(ward, world, world.data.weapons[self.weapon].owner, self.pos, self.id);
        return finishStep(self, world, a);
    }
    self.travel_due = true;
}

pub inline fn travelStraight(self: *Shot) void {
    self.travel_due = false;
    self.elapsed += 1;
    // TravelStrait expires before translating on its last turn.
    if (self.ttl != 1 or self.step == 0) self.pos = self.pos.add(self.dir.scaled(self.step));
    self.ttl -= 1;
}

// Only consecutive process delegates with matching dense slots can share
// a translation. Gather after collision callbacks and publish before the
// next delegate. Nothing here survives expiry, compaction or a world fork.
const HotShots = struct {
    x: [8]f32 align(32),
    y: [8]f32 align(32),
    dx: [8]f32 align(32),
    dy: [8]f32 align(32),
    step: [8]f32 align(32),
};

pub fn travelGroup(shots: *[8]Shot, entries: *const [8]@import("../sim/process.zig").Entry) bool {
    var hot: HotShots = undefined;
    for (shots, entries, 0..) |*shot, entry, i| {
        if (entry != .shot or entry.shot != shot.id or !shot.straight or !shot.travel_due) return false;
        hot.x[i] = shot.pos.x;
        hot.y[i] = shot.pos.y;
        hot.dx[i] = shot.dir.x;
        hot.dy[i] = shot.dir.y;
        hot.step[i] = shot.step;
    }
    const F = @Vector(8, f32);
    const x: [8]f32 = @as(F, hot.x) + @as(F, hot.dx) * @as(F, hot.step);
    const y: [8]f32 = @as(F, hot.y) + @as(F, hot.dy) * @as(F, hot.step);
    for (shots, 0..) |*shot, i| {
        shot.travel_due = false;
        shot.elapsed += 1;
        if (shot.ttl != 1 or shot.step == 0) shot.pos = .{ .x = x[i], .y = y[i] };
        shot.ttl -= 1;
    }
    return true;
}

test "straight travel batch is atomic and preserves scalar expiry and rounding" {
    var shots: [8]Shot = undefined;
    var entries: [8]@import("../sim/process.zig").Entry = undefined;
    for (&shots, &entries, 0..) |*shot, *entry, i| {
        const id: u32 = @intCast(i + 1);
        entry.* = .{ .shot = id };
        shot.* = .{
            .id = id,
            .weapon = 0,
            .attack = 0,
            .pos = .{ .x = -3.1, .y = 5.3 },
            .dir = .{ .x = 0.84, .y = -0.93 },
            .ttl = id,
            .pierce = 1,
            .height = 0,
            .step = if (i == 4) 0 else 3.7,
            .radius = 1,
            .origin = .{},
            .travel_due = true,
            .straight = true,
        };
    }
    var reference = shots;
    entries[7] = .{ .bloon = 8 };
    try std.testing.expect(!travelGroup(&shots, &entries));
    entries[7] = .{ .shot = 8 };
    try std.testing.expect(travelGroup(&shots, &entries));
    for (&reference, &shots) |*expected, *actual| {
        travelStraight(expected);
        try std.testing.expectEqual(expected.pos, actual.pos);
        try std.testing.expectEqual(expected.elapsed, actual.elapsed);
        try std.testing.expectEqual(expected.ttl, actual.ttl);
        try std.testing.expect(!actual.travel_due);
    }
}

pub fn travel(self: *Shot, world: *World) !void {
    if (self.straight) return travelStraight(self);
    self.travel_due = false;
    return travelSpecial(self, world);
}

fn travelSpecial(self: *Shot, world: *World) !void {
    // LinearTravel.Process (ff1410) follows the live target transform.
    if (self.motion.hook) |*hook| {
        _ = try @import("../towers/grapple.zig").advance(hook, world, self);
        return;
    }
    if (self.motion.spirit) |link| @import("../towers/heroes/corvus.zig").track(world, self, link);
    if (world.attack(self.attack).get(.missile)) |q| {
        _ = try @import("missile.zig").advance(&self.motion.missile, world, self, q);
        return;
    }
    // Lightning.Process runs in registration order. A target spawned
    // before the bolt has already moved when its position is sampled.
    if (world.attack(self.attack).get(.lightning)) |rule| {
        try lightning.advance(world, self, rule);
        self.elapsed += 1;
        self.ttl -|= 1;
        return;
    }
    // CarryProjectile.Process (1320b70) follows the host in process
    // order, after the collision pass has used the previous position.
    if (self.carrier) |host| {
        const b = Shot.carrierBloon(world, host) orelse {
            self.ttl = 0;
            return;
        };
        self.pos = b.pos;
        self.height = geometry.height(b, world);
    }
    const a = world.attack(self.attack);
    // Instant.Process (fe79d0) follows the victim after its movement
    // turn, even while RetargetOnContact is waiting for the next hop.
    if (a.instant and a.at_target and a.has(.bounce)) {
        if (world.indexOf(self.target)) |i| {
            const target = world.bloons.items[i];
            self.pos = target.pos;
            self.height = geometry.height(&target, world);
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
            const bounce = a.get(.bounce).?;
            if (bounce.delay != 0 and world.tick >= due) {
                if (flight.select(bounce, self, world, true)) |i| {
                    // Instant.SetTarget (fe8060) caches the endpoint
                    // even if the target leaks before the next move.
                    const target = world.bloons.items[i];
                    self.motion.end = target.pos;
                    self.motion.end_z = geometry.height(&target, world);
                }
            }
        }
        self.elapsed += 1;
        self.ttl -|= 1;
        return;
    }
    // RetargetOnContact.Process (ffdf80) runs before TravelStrait
    // for expiring ricochets and aimed single emissions. Dark Champion's non-expiring retarget
    // follows travel, using that turn's completed projectile position.
    var turn_after_travel: ?flight.Bounce = null;
    if (a.get(.bounce)) |bounce| if (self.motion.bounce_due) |due| {
        if (bounce.delay != 0 and self.elapsed >= due) {
            if (bounce.expire or (a.flags.aim_at_bloon and a.has(.post_bearing))) {
                _ = flight.select(bounce, self, world, false);
                if (self.pierce == 0) return finishStep(self, world, a);
            } else turn_after_travel = bounce;
        }
    };
    // Instant.Process (fe79d0) uses Target.Position, which includes
    // the selected collision circle. A fixed target is sampled once.
    if (a.follow_target) {
        if (self.ttl > 1) if (world.indexOf(self.target)) |i| {
            const b = &world.bloons.items[i];
            self.pos = b.pos;
            self.height = geometry.height(b, world);
        };
    } else if (a.instantWrapper()) |instant| {
        // Age.Process (fac0c0) expires before Instant updates the
        // transform, so the explosion sees the last completed position.
        if (self.ttl > 1 and (!instant.fixed or self.elapsed == 0)) {
            const live = world.indexOf(self.target);
            if (live) |i| {
                const target = world.bloons.items[i];
                // Instant.Process (fe79d0) caches the center as lastBloonPosition.
                // Only the live Target.Position includes the selected circle.
                self.motion.end = target.pos;
                self.motion.end_z = geometry.height(&target, world);
            } else if (instant.expire and self.target != 0) {
                self.ttl = 0;
                return finishStep(self, world, a);
            }
            self.pos = if (live != null) self.motion.end.add(self.motion.offset) else self.motion.end;
            if (!instant.ignore_z) self.height = self.motion.end_z;
            // SpawnEffect (fc6540) writes GetPositionOfTarget (fb2130)
            // for one frame, leaving Instant's last live position intact.
            // PCAT 117 omits the visual timer. The ballistic missile has
            // a target-position expiry and plays the effect halfway.
            if (live == null and !instant.fixed and self.elapsed + 1 == a.lifetime / 2) {
                for (a.triggers) |t| if (t.target_position) {
                    self.pos = self.origin;
                    self.height = self.motion.start_z;
                    break;
                };
            }
        }
    } else if (a.at_target and a.only_target and !a.has(.arrival)) {
        if (world.indexOf(self.target)) |i| {
            const target = world.bloons.items[i];
            self.pos = target.pos.add(self.motion.offset);
            self.height = geometry.height(&target, world);
        } else {
            self.ttl = 0;
            return;
        }
    }
    // Instant.Process (fe79d0) first sets a fixed track position
    // on the projectile's own turn, after its initial collision pass.
    if (self.elapsed == 0 and (a.has(.dispersion) or (a.at_target and a.has(.supply))) and !a.has(.arrival)) {
        self.pos = self.motion.end;
        self.height = self.motion.end_z;
    }
    self.elapsed += 1;
    // RefreshPierce.Process (ffb340) and ClearHitBloons.Process
    // (fc25a0) run after this tick's collisions. The new pierce
    // is already visible to the frame observer before the next scan.
    if (a.refresh > 0 and self.elapsed % a.refresh == 0) self.pierce = a.pierce;
    if (a.clear > 0 and self.elapsed % a.clear == 0) {
        self.hits.clearRetainingCapacity();
        for (self.events, 0..) |*state, i| {
            if (a.triggers[i].kind == .cluster) state.count = 0;
        }
    }
    // Trojan registers TrackTarget.Process (101a570) before TravelStrait
    // (101c890). The five-frame search clock includes this turn.
    if (a.value(.trojan) != 0) if (a.get(.seek)) |seek| {
        flight.process(seek, world, self, world.brackets.items);
    };
    if ((a.has(.arrival) or a.has(.deceleration)) and world.data.weapons[self.weapon].sky != null) self.zone_position = self.pos;
    if (self.motion.shard) |key| @import("../towers/frost.zig").orbit(world, self, key) else if (a.get(.frost_tracking)) |q| @import("../towers/frost.zig").advance(q, world, self, a) else flight.advance(&self.motion, self, world, a);
    if (world.map_actor) |s| if (s.active == self.id) @import("../maps/map_actor.zig").track(s, world, self);
    self.ttl -= 1;
    // Initialise (fb2a40) sets the model radius. CreateBonusProjectile
    // (fffa00) only transfers baseScale. Process (1000870) writes the
    // radius seen by the next CollisionChecker pass (1271b20).
    if (self.ttl != 0 and a.has(.size_growth)) {
        const scale = a.scale(self.elapsed, self.motion.size_base);
        if (scale <= 0) self.ttl = 0 else self.radius = a.radius * scale;
    }
    if (self.ttl == 0 and self.motion.ally != 0 and a.has(.mixture)) {
        if (@import("../towers/mixture.zig").find(world, self.motion.ally)) |ally|
            ally.receive(a.get(.mixture).?, world.data.weapons[self.weapon].owner);
    }
    if (a.get(.ward)) |ward| {
        if (self.ttl == 0 or self.pierce == 0) try @import("../towers/abilities/ward.zig").place(ward, world, world.data.weapons[self.weapon].owner, self.pos, self.id);
    }
    if (self.ttl == 0 and a.has(.carrier)) try @import("../towers/air/carrier.zig").create(world, self);
    if (self.ttl == 0 and a.value(.sentries).len != 0) try @import("../towers/sentry.zig").create(world, self);
    if (a.get(.pool)) |pool| {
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
    if (turn_after_travel) |bounce| _ = flight.select(bounce, self, world, false);
    try finishStep(self, world, a);
}

fn finishStep(self: *Shot, world: *World, a: *const model.Attack) !void {
    if (a.get(.heat_buff)) |buff| {
        if (self.ttl == 0 or (self.pierce == 0 and !a.value(.keep_empty))) try @import("../towers/abilities/heat.zig").Pulse.send(world, self.weapon, self.radius, buff);
    }
    if (a.triggers.len != 0) {
        if (self.ttl == 0 or (self.pierce == 0 and !a.value(.keep_empty))) {
            // Age.Process (fac0c0) calls Projectile.Expire (fb1d20) even
            // when ignorePierceExhaustion kept an empty payload alive.
            if (self.ttl == 0 and (self.pierce != 0 or a.value(.keep_empty))) try trigger(self, world, .expire, null, false);
            try trigger(self, world, .exhaust, null, false);
        } else try trigger(self, world, .progress, null, false);
    }
    if (a.value(.sky).len != 0 and (self.ttl == 0 or self.pierce == 0)) try @import("../towers/sky.zig").exhausted(world, self, a);
}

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
    try std.testing.expect(cooling(&shot, &a, false));
    shot.elapsed = 3;
    try std.testing.expect(cooling(&shot, &a, true));
    shot.elapsed = 4;
    try std.testing.expect(!cooling(&shot, &a, true));
    rules[0].cooldown = 1;
    shot.elapsed = 3;
    try std.testing.expect(!cooling(&shot, &a, false));
}
