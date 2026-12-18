//! SpiritTowerMovement owns a target, a heading and speed independent
//! of Corvus's attack. Only its search priority is taken from the parent.
const model = @import("../../catalog/model.zig");
const World = @import("../../sim/world.zig").World;
const none = model.none;
pub const Motion = @import("../../catalog/types/heroes.zig").Spirit.Motion;
pub const State = @import("../../sim/state/spirit.zig").State;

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
        }
        self.search_at = w.tick +| q.searchDelay;
        self.target = 0;
    }
    if (w.tick >= self.search_at) {
        self.search_at = w.tick +| q.searchDelay;
        var filter = w.attack(parent.attack).*;
        filter.filter = .{ .on_screen = false };
        filter.camo = camo;
        filter.global = true;
        filter.through = true;
        if (@import("../../bloons/bloon.zig").selectWithPreference(w, parent, &filter, null, null, &.{})) |aim| {
            self.target = aim.id;
            self.destination = w.bloons.items[w.indexOf(aim.id).?].pos;
            self.state = .chase;
            // Only a retained, valid target refreshes the retreat timer.
            self.idle_at = none;
        } else if (self.state == .chase and self.retreat_at <= w.tick) {
            self.state = .returning;
            self.reposition(w, q, parent.pos);
        }
    }
    if (self.state == .idle) {
        if (self.idle_at > w.tick) {
            self.towards(q, scale, turning);
            return;
        }
        self.reposition(w, q, parent.pos);
        self.state = .wander;
        // IdleReposition (10c8660) faces the destination immediately.
        const delta = self.destination.sub(self.pos);
        const length = @sqrt(delta.len2());
        self.dir = if (length > 0) delta.scaled(1 / length) else .{};
    }
    self.towards(q, scale, turning);
    if ((self.state == .returning or self.state == .wander) and self.destination.sub(self.pos).len2() < radius2) {
        self.idle_at = w.tick +| (if (self.state == .returning) @as(u32, 120) else w.rng.between(q.delayBetweenIdleMin, q.delayBetweenIdleMax));
        self.state = .idle;
    }
}
