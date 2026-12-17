//! SpiritTowerMovement owns a target, a heading and speed independent
//! of Corvus's attack. Only its search priority is taken from the parent.
const std = @import("std");
const model = @import("../../catalog/model.zig");
const Vec = @import("../../core/track.zig").Vec;
const World = @import("../../sim/world.zig").World;
const none = model.none;

pub const Motion = struct {
    distance: f32,
    tolerance: f32,
    accelerationPerFrame: f32,
    speed: f32,
    minSpeedPerFrame: f32,
    maxSpeedPerFrame: f32,
    rotation: f32,
    accelerateInAngle: f32,
    startDeceleratingIfAngleGreaterThan: f32,
    searchDelay: u32,
    delayUntilNoTargetRetreat: u32,
    delayBetweenIdleMin: u32,
    delayBetweenIdleMax: u32,

    pub fn valid(q: Motion) bool {
        return q.distance >= 1 and q.distance <= 1e5 and q.tolerance > 0 and q.accelerationPerFrame > 0 and
            q.minSpeedPerFrame > 0 and q.maxSpeedPerFrame >= q.minSpeedPerFrame and
            q.delayBetweenIdleMax > q.delayBetweenIdleMin and q.rotation > 0;
    }
};

fn round(x: f32) f32 {
    return model.roundEven(x * 100) / 100;
}

fn clamp(point: Vec, margin: f32) Vec {
    return .{ .x = std.math.clamp(point.x, margin - 150, 150 - margin), .y = std.math.clamp(point.y, margin - 116, 116 - margin) };
}

pub const State = struct {
    pos: Vec,
    dir: Vec = .{ .y = 1 },
    speed: f32 = 0,
    state: enum { chase, returning, wander, idle, track } = .idle,
    target: u32 = 0,
    destination: Vec,
    search_at: u32,
    retreat_at: u32 = 0,
    idle_at: u32 = none,
    path: u32 = 0,
    progress: f32 = 0,
    ready: [4]u32 = @splat(0),
    spin: f32 = 0,

    pub fn start(pos: Vec, frame: u32, q: Motion) State {
        return .{ .pos = pos, .destination = pos, .search_at = frame +| q.searchDelay };
    }

    // GetRandomPositionInRangeOfParent (10c7e10) samples an initial
    // rotation before the bounded retry loop, even when attempt one hits.
    fn reposition(self: *State, w: *World, q: Motion, parent: Vec) void {
        _ = w.rng.between(0, 360);
        for (0..5) |_| {
            const angle: f32 = @floatFromInt(w.rng.between(0, 360));
            const radius: f32 = @floatFromInt(w.rng.between(0, @intFromFloat(q.distance)));
            self.destination = parent.add(Vec.forward(angle).scaled(radius));
            if (@abs(self.destination.x) <= 150 and @abs(self.destination.y) <= 116) break;
        }
        self.destination = clamp(self.destination, 1);
    }

    // TrackTowards (10c8ff0) rounds scalar speed and angles to two
    // decimal places. Movement direction is truncated to three places.
    fn towards(self: *State, q: Motion, scale: f32, turning: f32) void {
        const delta = self.destination.sub(self.pos);
        if (delta.len2() <= 0.001) return;
        const angle = round(self.dir.angleTo(delta));
        const acceleration = q.accelerationPerFrame * scale;
        if (@abs(angle) < q.accelerateInAngle * turning) {
            self.speed += acceleration;
        } else if (@abs(angle) > q.startDeceleratingIfAngleGreaterThan * turning) {
            self.speed -= acceleration;
        }
        self.speed = round(std.math.clamp(self.speed, q.minSpeedPerFrame, q.maxSpeedPerFrame * scale));
        const dir = self.dir.rotated(round(std.math.clamp(angle, -q.rotation, q.rotation)));
        const length = @sqrt(dir.len2());
        if (length > 0) self.dir = .{ .x = @trunc(dir.x / length * 1000) / 1000, .y = @trunc(dir.y / length * 1000) / 1000 };
        self.pos = clamp(self.pos.add(self.dir.scaled(self.speed)), 0);
    }

    pub fn trample(self: *State, w: *World, reverse: bool) void {
        var best: f32 = std.math.inf(f32);
        self.path = 0;
        for (w.data.paths, 0..) |path, i| if (path.active) {
            self.path = @intCast(i);
            break;
        };
        for (w.bloons.items) |b| {
            if (b.hp == 0) continue;
            const left = w.data.paths[b.path].remaining(b.distance);
            if (left < best) {
                best = left;
                self.path = b.path;
            }
        }
        const path = w.data.paths[self.path];
        self.state = .track;
        self.progress = if (reverse) path.leak else path.spawn;
        self.pos = path.point(w.caches[self.path], self.progress);
    }

    pub fn along(self: *State, w: *World, speed: f32, reverse: bool) bool {
        const path = w.data.paths[self.path];
        self.progress += if (reverse) -speed else speed;
        self.pos = path.point(w.caches[self.path], self.progress);
        if (if (reverse) self.progress > path.spawn else self.progress < path.leak) return false;
        self.state = .idle;
        self.target = 0;
        self.search_at = w.tick;
        return true;
    }

    // UpdateTargetingState and GetTarget (10c9950, 10c8150). A search
    // uses the parent's origin and ignores obstacles and tower range.
    pub fn move(self: *State, w: *World, slot: u32, q: Motion, scale: f32, turning: f32, camo: bool, duplicate: bool) void {
        var parent = w.data.weapons[slot];
        parent.mode = if (duplicate) .Last else w.corvus.?.mode;
        const radius2 = q.tolerance * q.tolerance;
        if (self.target != 0) {
            if (w.indexOf(self.target)) |i| {
                const p = w.bloons.items[i].pos;
                self.destination = p;
                if (p.sub(self.pos).len2() >= radius2) {
                    self.retreat_at = w.tick +| q.delayUntilNoTargetRetreat;
                    self.towards(q, scale, turning);
                    return;
                }
                self.search_at = w.tick +| q.searchDelay;
            }
            self.target = 0;
        }
        if (w.tick >= self.search_at) {
            self.search_at = w.tick +| q.searchDelay;
            var filter = w.attack(parent.attack).*;
            filter.filter = .{ .on_screen = false };
            filter.camo = camo;
            filter.global = true;
            filter.through = true;
            filter.preference = &.{};
            if (@import("../../bloons/bloon.zig").select(w, parent, &filter, null, null)) |aim| {
                self.target = aim.id;
                self.destination = w.bloons.items[w.indexOf(aim.id).?].pos;
                self.state = .chase;
                self.retreat_at = w.tick +| q.delayUntilNoTargetRetreat;
                self.idle_at = none;
            } else if (self.state == .chase and self.retreat_at <= w.tick) {
                self.state = .returning;
                self.reposition(w, q, parent.pos);
            }
        }
        if (self.state == .idle) {
            if (self.idle_at > w.tick) return;
            self.reposition(w, q, parent.pos);
            self.state = .wander;
        }
        self.towards(q, scale, turning);
        if ((self.state == .returning or self.state == .wander) and self.destination.sub(self.pos).len2() < radius2) {
            self.state = .idle;
            self.idle_at = w.tick +| w.rng.between(q.delayBetweenIdleMin, q.delayBetweenIdleMax);
        }
    }
};
