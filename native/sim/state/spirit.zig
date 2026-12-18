const Motion = @import("../../catalog/types/heroes.zig").Spirit.Motion;
const none = model.none;
const World = @import("../world.zig").World;
const Vec = @import("../../core/track.zig").Vec;
const model = @import("../../catalog/model.zig");
const std = @import("std");

pub fn round(x: f32) f32 {
    return model.roundEven(x * 100) / 100;
}

pub fn clamp(point: Vec, margin: f32) Vec {
    return .{ .x = std.math.clamp(point.x, margin - 150, 150 - margin), .y = std.math.clamp(point.y, margin - 116, 116 - margin) };
}

pub const State = struct {
    pos: Vec,
    spawned: bool = false,
    aggression: bool = false,
    spear_target: u32 = 0,
    heading: f32 = 0,
    dir: Vec = .{ .y = 1 },
    speed: f32 = 0,
    accelerating: bool = false,
    last_direction: Vec = .{ .y = 1 },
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
    pub fn reposition(self: *State, w: *World, q: Motion, parent: Vec) void {
        _ = w.rng.between(0, 360);
        for (0..5) |_| {
            const angle: f32 = @floatFromInt(w.rng.between(0, 360));
            const radius: f32 = @floatFromInt(w.rng.between(0, @intFromFloat(q.distance)));
            self.destination = parent.add(Vec.forward(angle).scaled(radius));
            if (@abs(self.destination.x) <= 150 and @abs(self.destination.y) <= 116) break;
        }
        self.destination = clamp(self.destination, 1);
        self.destination = truncate(self.destination);
    }

    fn truncate(v: Vec) Vec {
        return .{ .x = @trunc(v.x * 1000) / 1000, .y = @trunc(v.y * 1000) / 1000 };
    }

    // TrackTowards (10c8ff0) rounds scalar speed and angles to two
    // decimal places. Movement direction is truncated to three places.
    pub fn towards(self: *State, q: Motion, scale: f32, turning: f32) void {
        const delta = self.destination.sub(self.pos);
        if (delta.len2() > 0.001) self.last_direction = delta;
        const angle = round(self.dir.angleTo(self.last_direction));
        const acceleration = q.accelerationPerFrame * scale;
        if (self.state == .idle or @abs(angle) > q.startDeceleratingIfAngleGreaterThan * turning) {
            self.accelerating = false;
        } else if (@abs(angle) < q.accelerateInAngle * turning) self.accelerating = true;
        self.speed += if (self.accelerating) acceleration else -acceleration;
        self.speed = round(std.math.clamp(self.speed, q.minSpeedPerFrame, q.maxSpeedPerFrame * scale));
        const dir = self.dir.rotated(round(std.math.clamp(angle, -q.rotation, q.rotation)));
        const length = @sqrt(dir.len2());
        if (length > 0) self.dir = .{ .x = @trunc(dir.x / length * 1000) / 1000, .y = @trunc(dir.y / length * 1000) / 1000 };
        self.pos = truncate(clamp(self.pos.add(self.dir.scaled(self.speed)), 0));
        if (self.accelerating and (self.state != .chase or self.target != 0)) {
            self.heading = round(delta.rotation());
        }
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
};
