//! Model-driven projectile travel. The ordering of movement and steering
//! follows the process delegates installed by the projectile behaviors.
const std = @import("std");
const specs = @import("../catalog/types/flight.zig");
const geometry = @import("../bloons/geometry.zig");
const Vec = @import("../core/track.zig").Vec;
const World = @import("../sim/world.zig").World;
const Shot = @import("projectile.zig").Shot;
const Attack = @import("../catalog/model.zig").Attack;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const step_seconds: f32 = 1.0 / 60.0;

pub const Pursuit = specs.Pursuit;

fn advancePursuit(p: Pursuit, shot: *Shot, delta: ?f32, turn: f32, age: u32) void {
    const m = &shot.motion;
    if (delta == null or @abs(delta.?) < p.@"align") {
        m.accelerating = true;
    } else if (@abs(delta.?) > p.brake) {
        m.accelerating = false;
    }
    const speed = if (age == 1) p.maximum else m.velocity;
    m.velocity = std.math.clamp(speed + (if (m.accelerating) p.acceleration else -p.acceleration), p.minimum, p.maximum);
    if (delta) |angle| shot.dir = shot.dir.rotated(std.math.clamp(angle, -turn, turn));
    shot.pos = shot.pos.add(shot.dir.scaled(m.velocity));
    if (age >= p.duration) shot.ttl = 1;
}

const seeking = @import("seeking.zig");
pub const Bracket = seeking.Bracket;

fn accelerated(value: f32, change: f32, maximum: f32) f32 {
    return if (std.math.signbit(change)) @max(0, value + change) else @min(maximum, value + change);
}

test "braking and accelerating clamp against different limits" {
    try std.testing.expectEqual(@as(f32, 4), accelerated(3, 2, 4));
    try std.testing.expectEqual(@as(f32, 7), accelerated(8, -1, 4));
    try std.testing.expectEqual(@as(f32, 0), accelerated(1, -2, 4));
}

pub const Seek = specs.Seek;

fn valid(self: Seek, world: *const World, shot: *const Shot, b: *const Bloon) bool {
    const a = world.attack(shot.attack);
    const layer = world.data.layers[b.layer];
    if (b.hp == 0 or b.invulnerable or shot.hasHit(b.id) or layer.camo and !a.sees_camo and !shot.inherit_camo) return false;
    if (!@import("eval.zig").allows(a.collision, layer, b, world)) return false;
    if (self.max_angle < 180 and @abs(shot.dir.angleTo(b.pos.sub(shot.pos))) > self.max_angle) return false;
    return a.ignore_blockers or world.data.terrain.clear(b.pos, geometry.height(b, world), shot.pos);
}

fn closest(self: Seek, world: *const World, shot: *const Shot, minimum: f32, nearest: bool, brackets: ?[]const Bracket) ?usize {
    var range = self.distance;
    if (self.lifetime_range) {
        const frames: f32 = @floatFromInt(world.attack(shot.attack).lifetime);
        // GetNewTarget (1019de0) subtracts elapsed time from the
        // travel model's lifespan. Deferred searches run after ageing.
        const remaining = world.attack(shot.attack).lifetime -| shot.elapsed;
        range = (@as(f32, @floatFromInt(remaining)) / frames) * (frames * shot.step);
    }
    const limit = range + @as(f32, if (world.cached) 2 else 0);
    var search = seeking.Search{ .origin = shot.pos, .range = range, .limit = limit, .nearest = nearest };
    // BloonManager.GetClosestTarget (1309fb0) takes the first valid
    // proxy in the closest segment. Ties follow Path.Process order.
    var candidates = if (brackets) |saved| world.factory.order(saved.len) else world.factoryOrder();
    if (brackets != null and world.targets.prior_order.items.len != 0) {
        candidates.slots = world.targets.prior_order.items;
        candidates.tail = candidates.end;
    }
    var off_track = false;
    while (candidates.next()) |i| {
        const b = &world.bloons.items[i];
        // Path.Process (12af4b0) precedes MoveWithWind.Process (135a620).
        // A returning bloon joins the segment list on the next tick.
        if (b.offTrack() or (brackets != null and brackets.?[i].off_track)) {
            off_track = true;
            continue;
        }
        // Diagnostics report filter failures even for distant candidates.
        // Otherwise defer the sight ray and angle tests until a bracket
        // could actually win. Equal ranks retain the first factory entry.
        if (world.events == null and (b.hp == 0 or b.invulnerable)) continue;
        if (world.events != null and !valid(self, world, shot, b)) {
            world.record(.consider, shot, null, i, null, if (shot.hasHit(b.id)) .history else .filter);
            continue;
        }
        if (minimum > 0 and b.pos.sub(shot.pos).len2() < minimum * minimum) continue;
        // GetClosestTarget (1309fb0) queries the same segment list as
        // attacks, using the proxy captured before the bloon moved.
        const center = if (world.cached) blk: {
            const q = if (brackets) |saved| saved[i] else Bracket{ .path = b.path, .distance = b.distance };
            const path = &world.data.paths[q.path];
            if (!path.canTargetSegment(q.distance, world.attack(shot.attack).collision.moab)) continue;
            break :blk path.center(world.caches[q.path], q.distance);
        } else b.pos;
        const d = center.sub(shot.pos).len2();
        if (world.events == null and nearest and d >= search.best) continue;
        const layer = &world.data.layers[b.layer];
        // GetClosestTarget (1309fb0) collects brackets before it
        // checks additional circles. A circle alone cannot register
        // a segment outside Path.IsSegmentInRange (12af0a0).
        const inside = (!world.cached or seeking.inBlimpQuery(d, range)) and
            search.contains(d, b.pos, world.collisionAxis(b.layer).*, if (layer.moab) layer.circles else &.{});
        if (world.events) |buf| buf.record(.{ .kind = .consider, .shot = shot.id, .bloon = b.id, .x = b.pos.x, .y = b.pos.y, .range = range, .distance2 = d, .rejected = if (!inside) .distance else null, .draws = world.rng.draws });
        if (inside and (world.events != null or valid(self, world, shot, b))) search.consider(i, d, b.distance);
    }
    // Path.Process (12af4b0) omits off-track bloons. GetClosestTarget
    // (1309fb0) only tries the grid in bucket order if no proxy qualified.
    if (search.target != null or !off_track) return search.target;
    var grid = world.collisions.query(shot.pos, range, false, false);
    while (grid.candidate()) |i| {
        const b = &world.bloons.items[i];
        if (!b.offTrack() or !valid(self, world, shot, b)) continue;
        if (minimum > 0 and b.pos.sub(shot.pos).len2() < minimum * minimum) continue;
        const layer = world.data.layers[b.layer];
        if (grid.matches(b.pos, layer.radius, layer.circles, world.collisionAxis(b.layer).*)) return i;
    }
    return null;
}

fn random(self: Seek, world: *World, shot: *Shot) ?usize {
    var count: u32 = 0;
    for (world.bloons.items) |*b| if (valid(self, world, shot, b)) {
        count += 1;
    };
    if (count == 0) return null;
    var pick = world.rng.between(0, count);
    for (world.bloons.items, 0..) |*b, i| if (valid(self, world, shot, b)) {
        if (pick == 0) return i;
        pick -= 1;
    };
    return null;
}

// CollisionChecker processes the whole volley before TrackTarget.Process
// (101a570). World.move finishes steering as older targets move.
// AdoraTrackTarget owns its own movement and runs in the flight step.
pub fn deferred(self: Seek) bool {
    return self.pursuit == null;
}

// GetClosestTarget (1309fb0) ranks the original segments. The
// validity delegate (101a2d0) tests live positions, including height.
pub fn process(self: Seek, world: *World, shot: *Shot, brackets: []const Bracket) void {
    const searching = shot.elapsed >= shot.motion.search_at;
    var acquired: ?usize = null;
    if (searching) {
        world.record(.search, shot, null, null, null, null);
        acquired = acquire(self, world, shot, brackets);
        world.record(.acquired, shot, null, null, null, null);
    }
    // Deferred seeking already resolved this id while acquiring.
    if (searching and self.delay == 0 and deferred(self) and shot.target != 0 and !world.process_list.bloons.duplicates) {
        turnToward(self, world, shot, acquired);
    } else steer(self, world, shot);
    // TrackTarget.CalculateDirection (1019aa0) consumes the current
    // limit before Accelerate.Process (fa5900) writes next tick's rate.
    // Acceleration also runs on ticks with no eligible target.
    if (world.attack(shot.attack).get(.acceleration)) |v| {
        shot.motion.turn_speed = accelerated(shot.motion.turn_speed orelse self.turn, v[2], v[3]);
    }
    if (world.events != null) world.record(.steer, shot, null, world.indexOf(shot.target), null, null);
}

fn acquire(self: Seek, world: *World, shot: *Shot, brackets: ?[]const Bracket) ?usize {
    const m = &shot.motion;
    const clock = shot.elapsed;
    var target = world.indexOf(shot.target);
    if (self.pursuit != null or clock >= m.search_at) {
        if (target == null or !valid(self, world, shot, &world.bloons.items[target.?])) {
            target = null;
            shot.target = 0;
            // TrackTarget.Process (101a570) clears the full Target.
            m.emission_target = .{};
        }
    }
    if (clock >= m.search_at) {
        m.search_at = clock +| 5;
        if (self.retarget and (self.always or target == null)) {
            target = if (self.delay != 0) random(self, world, shot) else closest(self, world, shot, 0, true, brackets);
            shot.target = if (target) |i| world.bloons.items[i].id else 0;
            // GetNewTarget (1019de0) installs a fresh Target (d06610).
            // CheckFraction (fc9470) forwards it to the child emission.
            if (target) |i| shot.retainTarget(world.attack(shot.attack), capture(&world.bloons.items[i], world)) else m.emission_target = .{};
            m.offset = .{};
        }
    }
    return target;
}

pub fn steer(self: Seek, world: *World, shot: *Shot) void {
    const m = &shot.motion;
    const age = shot.elapsed;
    // Initialise (101a180) timestamps the last search at creation.
    // On collision the controller clears that timestamp (1019bc0).
    if (self.delay != 0) {
        if (age < self.delay) {
            shot.target = 0;
            return advancePursuit(self.pursuit.?, shot, null, self.turn, age);
        }
        if (age == self.delay) {
            shot.target = 0;
            m.search_at = age;
        }
    }
    const target = if (deferred(self)) world.indexOf(shot.target) else acquire(self, world, shot, world.brackets.items);
    turnToward(self, world, shot, target);
}

fn turnToward(self: Seek, world: *const World, shot: *Shot, target: ?usize) void {
    const m = &shot.motion;
    const age = shot.elapsed;
    const delta: ?f32 = if (target) |i| shot.dir.angleTo(world.bloons.items[i].pos.add(m.offset).sub(shot.pos)) else null;
    if (self.pursuit) |p| return advancePursuit(p, shot, delta, self.turn, age);
    const turn = m.turn_speed orelse self.turn;
    var angle = std.math.clamp(delta orelse return, -turn, turn);
    if (self.turn_time != 0) angle = std.math.clamp(angle / self.turn_time, -turn, turn);
    shot.dir = shot.dir.rotated(angle);
}

pub const Arrival = specs.Arrival;

pub fn initialize(self: Arrival, shot: *Shot, end: Vec, z: f32) void {
    const m = &shot.motion;
    m.end = end;
    m.start_z = shot.height;
    m.end_z = z;
    m.duration = self.duration(end.sub(shot.pos), z - shot.height);
}

// ArriveAtTarget.OnBloonDestroyEvent (facb50) assigns a fixed
// position even when keepUpdatingTargetPos is off. SetTarget (fad7e0)
// recomputes travel time from the original launch point and keeps age.
pub fn updateTarget(self: Arrival, world: *const World, shot: *Shot, moving: bool) void {
    if (shot.target == 0 or world.attack(shot.attack).has(.dispersion)) return;
    const m = &shot.motion;
    for (world.bloons.items) |*b| {
        if (b.id != shot.target) continue;
        if (b.hp == 0) {
            shot.target = 0;
            // The replacement is a fixed point. Exhaustion must no
            // longer consult the destroyed object's model or pool slot.
            m.emission_target = .{};
            m.end = b.pos;
            m.end_z = geometry.height(b, world);
            m.duration = self.duration(m.end.sub(shot.origin), m.end_z - m.start_z);
        } else if (moving and self.follow) {
            m.end = b.pos.add(m.offset);
            m.end_z = geometry.height(b, world);
        }
        return;
    }
}

fn advanceArrival(self: Arrival, world: *const World, shot: *Shot) void {
    const m = &shot.motion;
    updateTarget(self, world, shot, true);
    if (self.rotate) {
        const diff = m.end.sub(shot.pos);
        const d = @sqrt(diff.len2());
        if (d > 0) shot.dir = .{ .x = diff.x / d, .y = diff.y / d };
    }
    const elapsed = @as(f32, @floatFromInt(shot.elapsed)) * step_seconds;
    const fraction: f32 = if (m.duration == 0) 1 else @min(1, elapsed / m.duration);
    const t = self.progress(fraction);
    shot.pos = shot.origin.add(m.end.sub(shot.origin).scaled(t));
    shot.height = m.start_z + (m.end_z - m.start_z) * t;
    if (self.above) {
        if (world.indexOf(shot.target)) |i| {
            if (world.data.layers[world.bloons.items[i].layer].moab) shot.height = 121;
        }
    }
    // HeightOffsetProjectile.Process (fe6af0) samples the original
    // arrival fraction and adds to the interpolated elevation.
    if (self.heights.len != 0 and !(fraction == 1 and self.expire)) shot.height += Arrival.interpolate(self.heights, fraction);
    m.landed = fraction == 1;
    if (m.landed and self.expire) shot.ttl = 1;
}

pub const Polyline = specs.Polyline;
pub const Curve = specs.Curve;

test "an eased path reaches its endpoint at peak X and returns" {
    const curve = Curve{
        .path = .{ .points = &.{ .{ 0, 0 }, .{ 0, 80 } }, .marks = &.{ 0, 80 } },
        .ease = .{ .points = &.{ .{ 0, 0 }, .{ 3, -4 }, .{ 0, -8 } }, .marks = &.{ 0, 5, 10 } },
    };
    try std.testing.expectEqual(40, curve.at(2.5).?.y);
    try std.testing.expectEqual(80, curve.at(5).?.y);
    try std.testing.expectEqual(40, curve.at(7.5).?.y);
    try std.testing.expectEqual(0, curve.at(10).?.y);
    try std.testing.expect(curve.at(10.01) == null);
}

pub const Bounce = specs.Bounce;

pub fn select(self: Bounce, shot: *Shot, world: *const World, instant: bool) ?usize {
    shot.motion.bounces += 1;
    shot.motion.bounce_due = null;
    const search = Seek{ .distance = self.distance };
    const use_path = if (self.delay == 0)
        !instant and world.brackets.items.len != 0
    else
        !instant or world.attack(shot.attack).at_target;
    // RetargetOnContact.Retarget (ffdfe0) uses the grid from Path.Process
    // (12af4b0). Later splits have positions but no entry in that grid.
    const saved = world.brackets.items;
    const count = if (instant) @min(world.targets.count orelse saved.len, saved.len) else saved.len;
    const brackets = if (use_path) saved[0..count] else null;
    const i = closest(search, world, shot, self.minimum, self.nearest, brackets) orelse {
        if (self.expire or instant) shot.pierce = 0;
        return null;
    };
    const diff = world.bloons.items[i].pos.sub(shot.pos);
    shot.target = world.bloons.items[i].id;
    // Retarget (ffdfe0) reuses the Target. Its bloon setter (d06c90)
    // changes identity but preserves the original lastBloonPosition.
    const ref = &shot.motion.emission_target;
    if (ref.id != 0) {
        ref.id = shot.target;
        ref.slot = null;
        ref.offset = world.data.layers[world.bloons.items[i].layer].heightOffset();
    }
    shot.motion.offset = .{};
    const d = @sqrt(diff.len2());
    // SilasTrackTarget.UpdateRotation (10036d0) keeps the last XYZ
    // direction if this target dies before the next travel turn.
    if (d > 0 and !world.attack(shot.attack).has(.frost_tracking)) shot.dir = .{ .x = diff.x / d, .y = diff.y / d };
    return i;
}

pub const Pool = specs.Pool;
pub const Fall = specs.Fall;
pub const Rail = specs.Rail;
pub const EmissionTarget = specs.EmissionTarget;

pub fn capture(b: *const Bloon, world: *const World) EmissionTarget {
    return .{ .id = b.id, .last_z = geometry.height(b, world), .offset = world.data.layers[b.layer].heightOffset() };
}

pub fn live(self: EmissionTarget, world: *const World) ?usize {
    if (self.slot) |slot| {
        const i = world.factory.actor(slot, world.bloons.items.len) orelse return null;
        return if (world.bloons.items[i].hp != 0) i else null;
    }
    return if (self.id == 0) null else world.indexOf(self.id);
}

pub fn surface(self: EmissionTarget, world: *const World) f32 {
    if (live(self, world)) |i| {
        const b = &world.bloons.items[i];
        return geometry.height(b, world) - world.data.layers[b.layer].heightOffset();
    }
    for (world.bloons.items) |b| {
        if (b.id == self.id) return self.last_z - world.data.layers[b.layer].heightOffset();
    }
    return self.last_z - self.offset;
}

pub fn beforeCompact(self: *EmissionTarget, world: *const World) void {
    if (self.id == 0) return;
    var it = world.factoryOrder();
    while (it.next()) |i| {
        const b = &world.bloons.items[i];
        if (if (self.slot) |slot| it.slot != slot else b.id != self.id) continue;
        self.id = b.id;
        self.offset = world.data.layers[b.layer].heightOffset();
        self.slot = if (b.hp == 0 and b.tombstone_frames == 0) it.slot else null;
        break;
    }
}

pub fn beforeFlush(self: *EmissionTarget, world: *const World) void {
    // Create can reuse a slot without any intervening deaths. Resolve
    // the occupant before Flush swaps it away from that slot.
    if (self.slot == null) return;
    if (live(self.*, world)) |i| {
        const b = &world.bloons.items[i];
        self.id = b.id;
        self.offset = world.data.layers[b.layer].heightOffset();
        self.slot = null;
    }
}

pub const Motion = specs.Motion;

pub fn advance(self: *Motion, shot: *Shot, world: *World, a: *const Attack) void {
    // RandomRangeTravelStrait.Process (ffa610) expires the projectile
    // instead of advancing it on the sampled lifespan's final tick.
    if (a.has(.random_range) and shot.ttl == 1) return;
    if (self.rail) |*r| {
        r.distance += if (r.reverse) -shot.step else shot.step;
        const routed = @import("../core/track.zig").Cursor.route(world.junctions, world.data.paths, &r.path, &r.distance, null);
        const path = world.data.paths[r.path];
        const cache = world.caches[r.path];
        const end = if (r.reverse)
            path.previous.len == 0 and (r.distance <= 0 or r.distance == path.spawn)
        else
            path.next.len == 0 and (r.distance >= path.length or r.distance == path.leak);
        if (!routed or end) {
            shot.ttl = 1;
        } else {
            // TravelAlongPath.Process (101b5c0) reads DistanceToPointInfo.
            // Only the emitting behavior supplies a vertical offset.
            shot.pos = path.pathPoint(cache, r.distance).add(r.offset);
            shot.height = cache.height(r.distance) + r.dz;
        }
        return;
    }
    if (a.get(.arrival)) |arrival| {
        if (!self.landed) return advanceArrival(arrival, world, shot);
    }
    if (a.get(.fall)) |fall| {
        if (self.ground == null) {
            self.ground = world.data.terrain.elevation(shot.pos) + fall.offset;
            self.descent = (shot.height - fall.offset) / fall.duration * step_seconds;
        }
        const next = shot.height - self.descent;
        // FallToGround.Process (fe2c20) expires before writing Z.
        // A child emitted on contact inherits the last airborne height.
        if (fall.expire and next <= self.ground.?) {
            shot.ttl = 1;
        } else shot.height = @max(self.ground.?, next);
        return;
    }
    if (a.get(.deceleration)) |v| {
        const previous = if (self.velocity == 0) shot.step else self.velocity;
        // RandomEmission.Emit (f3c150) scales both starting speed
        // and minimum speed. A constant-speed pellet can roll below
        // the unscaled floor.
        const minimum = if (v[0] == a.step) shot.step else if (a.step > 0) v[0] * (shot.step / a.step) else v[0];
        self.velocity = @max(minimum, previous - v[1]);
        shot.pos = shot.pos.add(shot.dir.scaled(self.velocity));
        self.traveled += self.velocity;
        if (self.traveled >= v[2]) {
            shot.ttl = 1;
        } else if (shot.pierce > 0) {
            if (v[3] > 0 and shot.step > minimum) {
                const lost: u32 = @intFromFloat(((shot.step - self.velocity) / (shot.step - minimum)) * v[3]);
                shot.pierce = @max(1, shot.pierce - @as(f32, @floatFromInt(lost -| self.reduction)));
                self.reduction = lost;
            }
            shot.ttl = @max(2, shot.ttl);
        }
        return;
    }
    if (a.get(.curve)) |curve| {
        self.traveled += if (curve.exit_step != 0) curve.exit_step else shot.step;
        const point = curve.at(self.traveled) orelse {
            if (curve.exit_step != 0) {
                shot.pos = shot.pos.add(shot.dir.scaled(shot.step));
            } else shot.pierce = 0;
            return;
        };
        // BaseEmit (f2dd80) derives EjectRotation from Direction.
        // FollowPath rotates by that stored angle, rounding once more.
        shot.pos = shot.origin.add(point.rotated(shot.dir.rotation()));
        // Golden Glaives run TravelStrait (101c890) as well as
        // FollowPath.ProcessFrame (fe3810) before retargeting.
        if (a.has(.bounce)) shot.pos = shot.pos.add(shot.dir.scaled(shot.step));
        return;
    }
    // TravelStrait.Process (101c890) expires before translation.
    // An expiry callback therefore sees the last completed step.
    if (shot.ttl == 1 and shot.step != 0) return;
    if (a.get(.curvy)) |curvy| {
        const turn = @as(f32, @floatFromInt(self.turn_sign)) * curvy[1];
        if (@abs(self.bend + turn) > curvy[0]) {
            self.turn_sign = -self.turn_sign;
        } else {
            self.bend += turn;
            shot.dir = shot.dir.rotated(turn);
        }
    }
    var step = shot.step;
    if (a.value(.seeking_mine)) if (world.blast) |b| {
        if (b.active(world, shot.weapon)) step *= b.rules.speed;
    };
    if (a.get(.acceleration)) |v| {
        if (shot.elapsed > 1) step = self.velocity;
        self.velocity = accelerated(step, v[0], v[1]);
    }
    const before = shot.pos;
    shot.pos = shot.pos.add(shot.dir.scaled(step));
    if (a.get(.rebound)) |clear| {
        if (world.data.terrain.intersect(before, shot.pos, shot.height)) |hit| {
            const edge = hit.edge;
            const delta = shot.pos.sub(before);
            const along = (2 * (shot.dir.x * edge.x + shot.dir.y * edge.y)) / edge.len2();
            shot.dir = edge.scaled(along).sub(shot.dir);
            const x: f64 = delta.x;
            const y: f64 = delta.y;
            const rest: f32 = @floatCast(@sqrt(x * x + y * y) * (1 - @as(f64, hit.time)));
            shot.pos = before.add(delta.scaled(hit.time)).add(shot.dir.scaled(rest));
            if (clear) shot.hits.clearRetainingCapacity();
        }
    }
    if (@abs(shot.pos.x) > 150 or @abs(shot.pos.y) > 116) {
        // ExpireProjectileAtScreenEdge (fe22d0) is registered before
        // MapBorderRebound on the combined models in this build.
        if (a.value(.screen_edge)) {
            shot.ttl = 1;
        } else if (a.has(.border) and @abs(before.x) <= 150 and @abs(before.y) <= 116) {
            // MapBorderRebound.Process (ff2060) reflects the measured
            // displacement and leaves the crossing position intact.
            var reflected = shot.pos.sub(before);
            if (@abs(shot.pos.x) > 150) reflected.x = -reflected.x else reflected.y = -reflected.y;
            const length = @sqrt(reflected.len2());
            if (length > 0) shot.dir = .{ .x = reflected.x / length, .y = reflected.y / length };
            if (a.get(.border).?) shot.hits.clearRetainingCapacity();
        }
    }
    if (a.get(.seek)) |seek| {
        if (shot.pierce <= 0) return;
        if (!deferred(seek)) steer(seek, world, shot);
    }
}
