//! The Encrypted creature fires an area attack and a separate grapple
//! volley. The dungeon statue owns one long-lived, upgradable projectile.
const std = @import("std");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const Shot = @import("../combat/projectile.zig").Shot;
const Match = @import("../sim/match.zig").Match;
const Vec = @import("../core/track.zig").Vec;
const frame: f32 = 1.0 / 60.0;

pub const Tracking = struct {
    maxTargetRange: f32,
    rotation: f32,
    minimumSpeed: f32,
    maximumSpeed: f32,
    acceleration: f32,
    accelerateInAngle: f32,
    startDeceleratingIfAngleGreaterThan: f32,
    orbitSpeed: f32,
    orbitDistance: f32,
    orbitTolerance: f32,
    searchDelay: u32,
    exclude: u64,
};

pub const Upgrade = struct { payload: u32, cost: u32 };

pub const Spec = struct {
    payload: u32,
    interval: u32,
    offset: [3]f32,
    tracking: ?Tracking = null,
    hook: ?@import("../towers/grapple.zig").Spec = null,
    reload: u32 = 0,
    upgrades: []const Upgrade = &.{},

    pub fn validate(q: Spec, n: usize) !void {
        if (q.payload >= n or q.interval == 0) return error.InvalidMapTower;
        if (q.hook) |h| {
            if (q.reload == 0) return error.InvalidMapTower;
            try h.validate(n);
        }
        if (q.tracking) |s| {
            if (s.maximumSpeed <= 0 or s.minimumSpeed < 0 or s.maximumSpeed < s.minimumSpeed or
                s.rotation <= 0 or s.orbitDistance <= 0 or s.orbitSpeed <= 0 or s.orbitSpeed > 360)
                return error.InvalidMapTower;
        }
        for (q.upgrades) |u| if (u.payload >= n or u.cost == 0) return error.InvalidMapUpgrade;
    }
};

pub const State = struct {
    spec: *const Spec,
    owner: i64,
    slot: u32 = model.none,
    angle: f32,
    fire: u32 = 0,
    hook: u32 = 0,
    level: usize = 0,
    active: u32 = model.none,
    velocity: f32 = 0,
    accelerating: bool = false,
    orbit: f32 = 0,
    returning: ?Vec = null,
    search: u32 = 0,

    pub fn attack(s: State) u32 {
        return if (s.level == 0) s.spec.payload else s.spec.upgrades[s.level - 1].payload;
    }

    // HasUpgradeableProjectiles.CanUpgrade / Upgrade (f9f880 / fa02c0).
    // Upgrade the existing shot without releasing it or resetting its hits.
    fn projectile(s: *const State, m: *const Match) ?*Shot {
        if (s.level >= s.spec.upgrades.len or s.active == model.none) return null;
        const w = if (m.world) |*w| w else return null;
        for (w.shots.items) |*p| if (p.id == s.active) return p;
        return null;
    }
    pub fn price(s: *const State, m: *const Match) ?u32 {
        if (s.projectile(m) == null) return null;
        return s.spec.upgrades[s.level].cost;
    }
    pub fn upgrade(s: *State, m: *Match) void {
        const p = s.projectile(m) orelse return;
        s.level += 1;
        p.attack = s.attack();
        const a = m.world.?.attack(p.attack);
        p.step = a.step;
        p.radius = a.radius;
    }

    pub fn advance(s: *State, w: *World) !void {
        if (s.slot == model.none) return;
        const weapon = w.data.weapons[s.slot];
        if (weapon.sold or weapon.muted_until > w.clock) return;
        const q = s.spec;
        if (q.hook) |*h| if (s.hook <= w.clock and h.available(w, false)) {
            try h.fire(w, s.slot, false);
            s.hook = w.clock +| q.reload;
        };
        if (s.fire > w.clock) return;
        if (q.tracking) |tracking| {
            if (s.active != model.none) {
                for (w.shots.items) |p| if (p.id == s.active) return;
            }
            s.active = w.next_shot;
            s.velocity = tracking.maximumSpeed * frame;
            s.search = w.clock +| tracking.searchDelay;
            s.accelerating = false;
            s.returning = null;
        }
        const id = s.attack();
        const a = w.attack(id);
        const offset = (Vec{ .x = q.offset[0], .y = q.offset[1] }).rotated(s.angle);
        const pos = weapon.pos.add(offset);
        try w.addShot(.{
            .id = w.next_shot,
            .weapon = s.slot,
            .attack = id,
            .pos = pos,
            .origin = pos,
            .dir = Vec.forward(s.angle),
            .height = weapon.height + q.offset[2],
            .ttl = a.duration(&w.rng),
            .pierce = a.pierce,
            .step = a.step,
            .radius = a.radius,
        });
        w.next_shot += 1;
        w.fire_count += 1;
        s.fire = w.clock +| q.interval;
    }

    // TrackTargetOrOrbitTower.TrackTowards (10182a0) keeps its previous
    // acceleration while the angle lies between the two cutoffs.
    fn steer(s: *State, p: *Shot, dest: Vec, q: Tracking) void {
        const angle = p.dir.angleTo(dest.sub(p.pos));
        if (@abs(angle) < q.accelerateInAngle) s.accelerating = true;
        if (@abs(angle) > q.startDeceleratingIfAngleGreaterThan) s.accelerating = false;
        const delta = q.acceleration * frame;
        s.velocity = std.math.clamp(s.velocity + if (s.accelerating) delta else -delta, q.minimumSpeed * frame, q.maximumSpeed * frame);
        p.dir = p.dir.rotated(std.math.clamp(angle, -q.rotation, q.rotation));
        p.pos = p.pos.add(p.dir.scaled(s.velocity));
    }

    fn valid(w: *World, p: *const Shot, b: *const @import("../bloons/bloon.zig").Bloon) bool {
        const a = w.attack(p.attack);
        return p.allows(w, b, a) and (a.ignore_blockers or w.data.terrain.clear(p.pos, p.height, b.pos));
    }

    // GetProjectileState / Process (1017110 / 1017bd0). The model's
    // secondary movement follows TravelStrait, then chooses the closest
    // visible target, an orbit point, or a return destination.
    pub fn track(s: *State, w: *World, p: *Shot) void {
        const q = s.spec.tracking orelse return;
        if (p.target != 0) {
            if (w.indexOf(p.target)) |idx| {
                const b = &w.bloons.items[idx];
                if (valid(w, p, b)) return s.steer(p, b.pos, q);
            }
            if (p.hasHit(p.target)) s.search = 0;
            p.target = 0;
        }
        if (w.clock >= s.search) {
            s.search = w.clock +| q.searchDelay;
            // BloonManager.GetTarget receives the tower position and
            // TargetType.close. IsBloonValid checks the projectile's ray.
            const source = w.data.weapons[s.slot].pos;
            var best = q.maxTargetRange * q.maxTargetRange;
            var destination: Vec = undefined;
            for (w.bloons.items) |*b| {
                const distance = b.pos.sub(source).len2();
                if (distance >= best or !valid(w, p, b)) continue;
                p.target = b.id;
                destination = b.pos;
                best = distance;
            }
            if (p.target != 0) {
                s.returning = null;
                return s.steer(p, destination, q);
            }
        }
        const d = p.pos.sub(p.origin);
        const radius = @sqrt(d.len2());
        if (@abs(radius - q.orbitDistance) <= q.orbitTolerance) {
            s.returning = null;
            s.orbit += q.orbitSpeed;
            if (s.orbit > 360) s.orbit -= 360;
            p.pos = p.origin.add((Vec{ .x = -q.orbitDistance }).rotated(s.orbit));
            return;
        }
        if (s.returning == null) {
            // SetTowerOrbitDestination (10180e0) adds the displacement
            // first, then divides both coordinates by length * distance.
            const factor = radius * q.orbitDistance;
            s.returning = if (factor > 0) p.origin.add(d).scaled(1 / factor) else p.origin.add(.{ .x = -q.orbitDistance });
            const delta = s.returning.?.sub(p.origin);
            var angle: f32 = @floatCast(std.math.atan2(@as(f64, delta.y), @as(f64, delta.x)));
            if (angle < 0) angle += 2 * std.math.pi;
            s.orbit = angle * @import("../core/track.zig").degrees;
        }
        s.steer(p, s.returning.?, q);
    }
};
