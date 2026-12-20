//! DiamondbackBehavior. The controller carries health and moves on the
//! track. Hits land on ordinary, independent segment entities. Damage to
//! all segments is transferred to the controller once per processing tick.
const model = @import("../catalog/model.zig");
const state = @import("state.zig");
const emit = @import("emission.zig");
const runtime = @import("runtime.zig");
const Serpent = @import("spec.zig").Serpent;
const Actor = state.Actor;
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;

fn offset(q: Serpent, i: usize, tail: bool) f32 {
    if (i == 0) return 0;
    const d = q.spacing * @as(f32, @floatFromInt(i)) + q.head_spacing;
    return if (tail) d + q.tail_spacing else d;
}

pub fn begin(w: *World, b: *Bloon, s: *Actor, q: Serpent) !void {
    // SpawnSegments (1326260). Entry is deferred until the first process
    // pass so growing the bloon list cannot invalidate the spawn callback.
    s.setInvulnerable(w, b, true);
    const last = q.segments + 1;
    for (0..last + 1) |i| {
        try emit.queue(w, .{
            .owner = b.encounter,
            .path = b.path,
            .wave = b.wave,
            .layer = if (i == 0) q.head else if (i == last) q.tail else q.body,
            .origin = .segment,
            .started = w.clock,
            .ahead = -offset(q, i, i == last),
        });
    }
}

fn segment(w: *World, b: *const Bloon, owner: u32) ?*Actor {
    if (b.hp == 0 or b.encounter == model.none) return null;
    const s = w.boss.actor(b);
    return if (s.parent == owner and s.spec(w).family().segment()) s else null;
}

fn shield(parent: *Actor, tail: *Actor, q: Serpent) void {
    parent.segment.rebuild = model.none;
    tail.armour = @intFromFloat(@as(f32, @floatFromInt(parent.maximum)) * q.shield);
}

pub fn attach(w: *World, s: *Actor) void {
    const owner = &w.boss.actors.items[s.parent];
    const q = owner.spec(w).behavior.Diamondback;
    if (s.spec(w).behavior == .DiamondbackTail) shield(owner, s, q);
    if (owner.bloon(w).?.landing != 0) s.setInvulnerable(w, s.bloon(w).?, true);
}

// OnTailShieldBroken (1325d30) changes damageModifier for the complete
// controller, including head and middle segment damage on the same tick.
pub fn broken(w: *World, s: *Actor) void {
    if (s.parent == model.none) return;
    const parent = &w.boss.actors.items[s.parent];
    parent.segment.rebuild = w.clock +| parent.spec(w).behavior.Diamondback.regenerate;
}

pub fn hit(w: *World, b: *Bloon, s: *Actor, amount: u32) !u32 {
    if (s.parent == model.none) return amount;
    const controller = &w.boss.actors.items[s.parent];
    const root = controller.bloon(w) orelse return 0;
    const cfg = controller.spec(w);
    if (s.spec(w).behavior != .DiamondbackTail) {
        // DamageTakenTrigger.Damage (134f5b0). Only the bleed counter
        // clamps damage to the health remaining up to the next skull.
        const hp: f32 = @floatFromInt(controller.maximum);
        const limit: u32 = if (controller.skulls < cfg.skulls.len) @intFromFloat(hp * cfg.skulls[controller.skulls]) else 0;
        const step: u32 = @max(1, @as(u32, @intFromFloat(@round(hp * cfg.behavior.Diamondback.bleed))));
        s.segment.counted +|= @min(amount, root.hp -| limit);
        const event = if (s.spec(w).behavior == .DiamondbackHead) @import("spec.zig").Event.head else .body;
        try emit.trigger(w, b, event, s.segment.counted / step);
        s.segment.counted %= step;
    }
    return @min(amount, b.hp - 1);
}

pub fn skull(w: *World, b: *Bloon, s: *Actor, q: Serpent) !void {
    // BreakMiddleSegment (1325010), OnBossSkull (1325870).
    var broken_one = false;
    s.release = w.clock +| q.pause;
    for (w.bloons.items) |*child| {
        const part = segment(w, child, b.encounter) orelse continue;
        if (!broken_one and part.spec(w).behavior == .DiamondbackMiddle) {
            child.hp = 0;
            broken_one = true;
            continue;
        }
        if (part.spec(w).behavior == .DiamondbackTail) shield(s, part, q);
        part.setInvulnerable(w, child, true);
        try emit.trigger(w, child, .skull, 1);
    }
}

pub fn advance(w: *World, b: *Bloon, s: *Actor, q: Serpent) !void {
    // UpdateHealth (1327450). Restore the segments first. A skull can
    // remove a middle segment and change the tail state immediately.
    var amount: u32 = 0;
    for (w.bloons.items) |*child| {
        const part = segment(w, child, b.encounter) orelse continue;
        amount +|= part.maximum -| child.hp;
        child.hp = part.maximum;
    }
    if (amount != 0) {
        const adjusted: u32 = if (s.segment.rebuild == model.none) amount else @intFromFloat(@min(2_000_000_000, @as(f32, @floatFromInt(amount)) * q.multiplier));
        b.hp -|= try runtime.thresholds(w, b, s, adjusted);
        if (b.hp == 0) {
            runtime.killed(w, b);
            return;
        }
    }
    // UpdateSegmentPositions (13279a0) closes the gap left by each
    // broken segment. Keep the distance valid for the track cache.
    var middle: usize = q.segments -| s.skulls;
    for (w.bloons.items) |*child| {
        const part = segment(w, child, b.encounter) orelse continue;
        const tail = part.spec(w).behavior == .DiamondbackTail;
        if (tail and s.segment.rebuild <= w.clock) shield(s, part, q);
        // SpawnSegments inserts each new middle at index one.
        const i = if (tail) q.segments + 1 -| s.skulls else if (part.spec(w).behavior == .DiamondbackHead) 0 else middle;
        const distance = b.distance - offset(q, i, tail);
        child.path = b.path;
        const start = w.data.paths[b.path].spawn - w.data.layers[child.layer].radius * 1.25;
        const rotation = child.rotation;
        emit.position(w, child, @max(start, distance));
        if (w.clock != s.started +| 1 and w.data.layers[child.layer].circles.len != 0) {
            // UpdateSegmentPositions (13279a0) uses the controller's
            // total speed for LerpAngle, not the stationary segment's.
            const motion = @import("../bloons/bloon.zig");
            const step = motion.speedFrames(b, w.data.layers[b.layer]) * b.track_speed * w.map_speed;
            const heading = child.rotation;
            child.orient(rotation);
            motion.turnAlongPath(child, heading, step);
            w.collisionAxis(child.layer).* = child.axis;
        }
        // SpawnDeathAnim.Process (1363040) clears the segment
        // override after the last stationary turn.
        part.setInvulnerable(w, child, b.landing > w.clock +| 1 or (s.release != model.none and w.clock < s.release));
        if (part.spec(w).behavior == .DiamondbackMiddle) middle -|= 1;
    }
}

pub fn remove(w: *World, b: *const Bloon) void {
    for (w.bloons.items) |*child| {
        if (segment(w, child, b.encounter) != null) child.hp = 0;
    }
}
