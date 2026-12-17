//! Spikeageddon.CreateBaseProjectiles (118e840) creates one reverse traversal
//! per exit. Each traversal owns its position, target queue and landing clock.
const std = @import("std");
const supply = @import("../supply.zig");
const World = @import("../../sim/world.zig").World;

pub const Spec = struct {
    count: u32,
    speed: f32,
    reach: f32,
    launch: u32,
    land: u32,
    attack: u32,

    pub fn valid(q: Spec, attacks: usize) bool {
        return q.count > 0 and q.count <= 256 and q.speed > 0 and q.reach > 0 and q.attack < attacks;
    }
};

const Lane = struct {
    path: u32,
    distance: f32,
    previous: ?f32 = null,
    done: bool = false,
    cursor: usize = 0,
    landing: ?supply.Spot = null,
    due: u32 = 0,
    waiting: std.ArrayList(supply.Spot) = .empty,

    // QueueProjectile (fcdcc0) reads GetTarget twice. The first call
    // checks validity and advances currentPoint, the second supplies the spot.
    fn enqueue(l: *Lane, w: *World, q: Spec, path: usize) !void {
        const pos = w.data.paths[path].point(w.caches[path], l.distance);
        const sites = try supply.shuffled(w, pos, q.reach);
        if (sites.len == 0) return;
        if (l.cursor >= sites.len) l.cursor = 0;
        l.cursor = (l.cursor + 1) % sites.len;
        try l.waiting.append(w.alloc, sites[l.cursor]);
        l.cursor += 1;
    }

    fn advance(l: *Lane, w: *World, q: Spec, slot: u32) !bool {
        if (l.done) return false;
        const old = l.path;
        l.distance -= q.speed / 60;
        const routed = @import("../../core/track.zig").Cursor.route(w.junctions, w.data.paths, &l.path, &l.distance, null);
        const path = w.data.paths[l.path];
        l.done = !routed or (path.previous.len == 0 and (l.distance <= 0 or l.distance == path.spawn));
        // CreateProjectilesAlongPathWhenClose.Process (fcd8c0) clears
        // pending targets and emits immediately on a new path. A linked
        // path has no local exit, so its native leak distance is -1.
        const exit: f32 = if (path.next.len == 0) path.leak else -1;
        const spacing = exit / @as(f32, @floatFromInt(q.count));
        if (old != l.path or l.previous == null) {
            l.waiting.clearRetainingCapacity();
            try l.enqueue(w, q, l.path);
            l.previous = l.distance;
        }
        if (!l.done and l.previous.? - l.distance >= spacing) {
            try l.enqueue(w, q, l.path);
            l.previous = l.distance;
        }
        // The creation delay precedes the landing delay. OnDestroy
        // (fcd6b0) emits a target in flight, but discards the remaining queue.
        if (l.due != 0 and w.tick >= l.due and l.landing == null) {
            l.landing = l.waiting.pop();
            l.due = w.tick +| q.land;
        }
        if (l.landing) |p| if (w.tick >= l.due or l.done) {
            try @import("../frost.zig").emit(w, slot, q.attack, p.pos, p.height);
            l.landing = null;
            l.due = 0;
        };
        if (l.due == 0 and l.waiting.items.len != 0) l.due = w.tick +| q.launch;
        return !l.done;
    }
};

pub const Volley = struct {
    owner: i64,
    slot: u32,
    spec: Spec,
    lanes: std.ArrayList(Lane) = .empty,

    fn add(v: *Volley, w: *World, path: u32, distance: f32) !void {
        if (v.lanes.items.len >= @import("../../catalog/model.zig").max_entities) return error.TooManyProjectiles;
        try v.lanes.append(w.alloc, .{ .path = path, .distance = distance });
        w.next_shot += 1;
    }

    pub fn start(w: *World, slot: u32, q: Spec) !void {
        // A second cast detonates surviving piles instead of starting over
        // (118f4c0, 11a19b0). The common expiry pass emits their children.
        var detonate = false;
        for (w.shots.items) |*shot| if (shot.attack == q.attack) {
            shot.ttl = 1;
            detonate = true;
        };
        if (detonate) return;
        var volley = Volley{ .owner = w.data.weapons[slot].owner, .slot = slot, .spec = q };
        for (w.data.paths, 0..) |path, i| {
            if (!path.enabled or path.next.len > 0) continue;
            try volley.add(w, @intCast(i), path.leak);
        }
        w.spikes = volley;
    }

    pub fn copy(v: Volley, a: std.mem.Allocator, slot: u32) !Volley {
        var next = v;
        next.slot = slot;
        next.lanes = try v.lanes.clone(a);
        for (next.lanes.items) |*lane| lane.waiting = try lane.waiting.clone(a);
        return next;
    }

    pub fn advance(v: *Volley, w: *World) !bool {
        var running = false;
        for (0..v.lanes.items.len) |i| {
            const l = &v.lanes.items[i];
            const before = l.path;
            if (try l.advance(w, v.spec, v.slot)) running = true;
            const after = l.path;
            if (before == after) continue;
            // Spikeageddon.OnProjectilePathChanged (118f220) branches
            // onto each other distinct predecessor from its far end.
            const previous = w.data.paths[before].previous;
            for (previous, 0..) |branch, j| {
                if (branch.id == after or !w.data.paths[branch.id].enabled) continue;
                for (previous[0..j]) |seen| {
                    if (seen.id == branch.id) break;
                } else {
                    try v.add(w, branch.id, w.data.paths[branch.id].length);
                    running = true;
                }
            }
        }
        return !running;
    }
};
