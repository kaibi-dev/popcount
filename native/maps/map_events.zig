//! Discrete map triggers. Simulation actions retain the authored order.
//! All references are resolved to catalog indices during ingestion.
const std = @import("std");
const maps = @import("maps.zig");
const Match = @import("../sim/match.zig").Match;
const none = @import("../catalog/model.zig").none;

pub fn prime(n: u32) bool {
    if (n <= 2) return n == 2;
    if (n % 2 == 0) return false;
    var divisor: u32 = 3;
    while (divisor <= n / divisor) : (divisor += 2) if (n % divisor == 0) return false;
    return true;
}

pub const Trigger = struct {
    kind: enum { created, start, after, sold, moab, boss, click, tower, lives, reverse, elapsed, loaded, pops, chip, crypt },
    center: [2]f32 = .{ 0, 0 },
    tcboo: bool = false,
    tower: []const u8 = "",
    tiers: [3]u32 = @splat(0),
    area: ?u32 = null,
    threshold: f32 = 0,
    object: i64 = 0,
    round: u32 = 0,
    period: u32 = 0,
    relative: bool = false,
    catchUp: bool = false,
    prime: bool = false,

    // AfterRoundTrigger.TriggerCond (12b9cf0) and StartRoundTrigger.TriggerCond
    // (12cfb90) use completed and spawned round counters respectively.
    fn met(t: Trigger, m: *const Match, signal: Signal, progress: Progress) bool {
        if (signal.kind != t.kind) return false;
        switch (t.kind) {
            .created, .moab, .boss, .chip, .crypt => return true,
            .loaded => return false,
            .sold, .click => return t.object == signal.id,
            .pops => return signal.id == t.object,
            .tower => {
                // A normal T5 must never unlock a TCBOO-only event.
                const unit = m.tower(signal.id) orelse return false;
                if (t.tcboo and !unit.temple.vengeful) return false;
                if (t.tower.len != 0 and !std.mem.eql(u8, t.tower, m.data().shop[unit.shop].name)) return false;
                for (t.tiers, unit.tiers) |need, have| if (have < need) return false;
                if (t.area) |i| if (!m.data().maps.regions[i].area.inside(unit.pos)) return false;
                return true;
            },
            .lives => {
                const starting: f32 = @floatCast(m.data().setup.lives);
                const cutoff = if (t.relative) @ceil(starting * t.threshold) else t.threshold;
                return signal.before > cutoff and m.lives <= cutoff;
            },
            .reverse => return std.mem.eql(u8, m.data().mode, "Reverse"),
            .elapsed => return progress.due <= m.clock + 1,
            .start, .after => {
                const n = if (t.relative) signal.number -| (m.data().start - 1) else signal.number;
                if (n == t.round or (t.catchUp and progress.count == 0 and t.round < n)) return true;
                if (n > t.round and t.period > 0) return (n - t.round) % t.period == 0;
                return t.prime and prime(n + @as(u32, @intFromBool(t.kind == .start)));
            },
        }
    }
};

// ShipCaptureControllerModel.GetShipStatus (1495390) uses zero-based
// rounds. Only docked ships (status 2) have active planks.
fn docked(round: u32, left: bool) bool {
    const index = round - 1;
    if (index < 39) {
        const phase = (index + @as(u32, if (left) 5 else 0)) % 10;
        return phase <= 3 or phase == 9;
    }
    const phase = (index + 15 - @as(u32, if (left) 30 else 40)) % 15;
    return phase <= 8 or phase == 14;
}

pub const Step = struct {
    kind: enum { area, cycle, sell, active, event, path, control, ship, zone, motion, pause, fire, replace, reduce, flame, summon },
    center: [2]f32 = .{ 0, 0 },
    radius: f32 = 0,
    initial: bool = false,
    target: u32 = none,
    enabled: bool = true,
    relative: bool = false,
    period: u32 = 1,
    regions: []const u32 = &.{},

    fn validate(q: Step, spec: *const maps.Spec, lanes: usize) !void {
        const valid = switch (q.kind) {
            .area, .pause => q.target < spec.regions.len,
            .summon => spec.power != null,
            .flame => q.target < 2 and q.period != 0,
            .fire => q.target < spec.shots.len,
            .replace => q.target < spec.events.len and q.period < spec.shots.len,
            .reduce => q.target < spec.events.len and q.period != 0,
            .motion => q.target < spec.motions.len,
            .path, .ship => q.target < lanes,
            .zone => spec.targeting and q.radius > 0 and q.radius <= 10000,
            .cycle => q.period > 0 and q.regions.len != 0,
            .sell, .active => q.target < spec.obstacles.len,
            .event => q.target < spec.events.len,
            .control => q.target < spec.controls.len,
        };
        if (!valid) return error.InvalidMapAction;
        for (q.regions) |region| if (region >= spec.regions.len) return error.InvalidMapAction;
    }

    fn perform(q: Step, m: *Match, signal: Signal) void {
        switch (q.kind) {
            .zone => maps.targetZone(m, q.center, q.radius, q.enabled),
            // The engine uses wall time for these two flames. Offline
            // actions represent one real second as 60 simulation ticks.
            .summon => m.maps.power.queue(m),
            .flame => m.maps.gizmos.flames[q.target] = m.tick +| q.period,
            .fire => m.maps.fire.queue(m, q.target),
            .replace => {
                for (m.data().maps.events[q.target].steps) |step| if (step.kind == .fire) {
                    m.maps.fire.pending[step.target].replacement = q.period;
                };
            },
            .reduce => {
                const progress = &m.maps.events[q.target];
                progress.reduction +|= q.period;
                for (m.data().maps.events[q.target].triggers) |t| if (t.kind == .elapsed and progress.due != none) {
                    progress.due = @min(progress.due, m.clock +| @max(1, t.period -| progress.reduction));
                    m.maps.next_time = @min(m.maps.next_time, progress.due);
                };
            },
            .motion => m.maps.motion.start(m, q.target),
            .pause => {
                for (m.towers.items) |*tower| {
                    if (q.enabled and maps.regionAt(m, tower) == q.target) tower.suspended_by = q.target;
                    if (!q.enabled and tower.suspended_by == q.target) tower.suspended_by = null;
                }
                m.dirty = true;
            },
            .path, .ship => {
                const enabled = if (q.kind == .ship) docked(signal.number, q.enabled) else q.enabled;
                const path = &m.maps.paths[q.target];
                if (path.enabled == enabled) return;
                path.enabled = enabled;
                path.active = enabled;
                m.maps.reroute = true;
                m.dirty = true;
            },
            .area => maps.change(m, q.target, if (q.enabled) .original else .hidden, false),
            .sell => {
                if (m.maps.sales[q.target].sold) return;
                m.maps.multiplier += m.data().maps.obstacles[q.target].increment;
                maps.complete(m, q.target);
            },
            .active => m.maps.sales[q.target].active = q.enabled,
            .event => enable(m, q.target, q.enabled),
            .control => m.maps.controls[q.target].enabled = q.enabled,
            .cycle => {
                // CycleAreasAction.PerformAction (12bada0) mutates the chosen
                // area first, then the other entries in cyclic order.
                const round = signal.number -| 1;
                const relative = if (q.relative) round -| (m.data().start - 1) else round;
                const at = (relative / q.period) % q.regions.len;
                for (0..q.regions.len) |j| {
                    const show = (j == 0) == q.enabled;
                    const id = q.regions[(j + at) % q.regions.len];
                    maps.change(m, id, if (show) .original else .hidden, false);
                }
            },
        }
    }
};

pub const Event = struct {
    id: i64,
    active: bool,
    once: bool,
    all: bool,
    triggers: []const Trigger,
    steps: []const Step,

    pub fn validate(e: Event, spec: *const maps.Spec, lanes: usize) !void {
        if (e.id < 0 or e.triggers.len == 0 or e.triggers.len > 64 or e.steps.len > 1024) return error.InvalidMapEvent;
        for (e.triggers) |t| {
            if (t.area) |i| if (i >= spec.regions.len) return error.InvalidMapTrigger;
            if (t.kind == .pops and (t.round == 0 or t.threshold <= 0)) return error.InvalidMapTrigger;
            if (t.kind == .elapsed and t.period == 0) return error.InvalidMapTrigger;
            if (t.kind == .click) {
                for (spec.controls) |c| {
                    if (c.id == t.object) break;
                } else return error.InvalidMapTrigger;
            }
        }
        for (e.triggers) |t| if (t.kind == .sold) {
            for (spec.obstacles) |o| {
                if (o.id == t.object) break;
            } else return error.InvalidMapTrigger;
        };
        for (e.steps) |q| try q.validate(spec, lanes);
    }
};

pub const Progress = struct {
    active: bool,
    count: u32 = 0,
    flags: u64 = 0,
    due: u32 = none,
    reduction: u32 = 0,
};

pub const Signal = struct {
    kind: @FieldType(Trigger, "kind"),
    number: u32 = 0,
    before: f64 = 0,
    id: i64 = -1,
};

fn enable(m: *Match, i: usize, active: bool) void {
    const progress = &m.maps.events[i];
    progress.active = active;
    for (m.maps.fire.counters) |*q| if (q.event == i) {
        q.active = active;
    };
    progress.due = none;
    if (!active) return;
    for (m.data().maps.events[i].triggers) |t| if (t.kind == .elapsed) {
        progress.due = m.clock +| @max(1, t.period -| progress.reduction);
        m.maps.next_time = @min(m.maps.next_time, progress.due);
    };
}

// MapEvent.TriggerTriggered and Trigger (12c68b0 / 12c68e0). One-shot
// subscriptions must be retired before a linked obstacle can signal back.
pub fn notify(m: *Match, signal: Signal) void {
    for (m.data().maps.events, m.maps.events) |event, *state| {
        if (!state.active or (event.once and state.count != 0)) continue;
        var triggered = false;
        for (event.triggers, 0..) |t, i| {
            if (!t.met(m, signal, state.*)) continue;
            if (t.kind == .elapsed) state.due = none;
            state.flags |= @as(u64, 1) << @intCast(i);
            triggered = true;
        }
        if (!triggered or (event.all and @popCount(state.flags) != event.triggers.len)) continue;
        state.count +|= 1;
        state.flags = 0;
        for (event.steps) |step| step.perform(m, signal);
        if (m.data().maps.buffed and m.dirty and m.towers.items.len != 0) m.refresh();
    }
}

// Spawner.Emit (12b2220) signals PreBloonSpawn before choosing the
// spawn route. Reserve only the first qualifying tick of a pending event.
pub fn schedule(m: *Match) void {
    m.maps.moab_due = none;
    m.maps.boss_due = none;
    for (m.data().maps.events, m.maps.events) |event, state| {
        if (!state.active or (event.once and state.count != 0)) continue;
        for (event.triggers) |t| {
            const due = switch (t.kind) {
                .boss => &m.maps.boss_due,
                .moab => &m.maps.moab_due,
                else => continue,
            };
            if (due.* != none) continue;
            const data = &m.world.?.data;
            for (data.schedule) |spawn| {
                const layer = &data.layers[spawn.layer];
                if (!(if (t.kind == .boss) layer.is_boss else layer.moab)) continue;
                due.* = m.tick + spawn.frame;
                break;
            }
        }
    }
}
pub fn before(m: *Match) void {
    if (m.maps.motion.moving) m.maps.motion.advance(m);
    if (m.maps.next_time <= m.clock + 1) {
        m.maps.next_time = none;
        notify(m, .{ .kind = .elapsed, .number = m.number });
        for (m.maps.events) |p| if (p.active and p.due > m.clock + 1) {
            m.maps.next_time = @min(m.maps.next_time, p.due);
        };
    }
    if (m.maps.boss_due <= m.tick + 1) {
        m.maps.boss_due = none;
        notify(m, .{ .kind = .boss, .number = m.number });
    }
    if (m.maps.moab_due > m.tick + 1) return;
    m.maps.moab_due = std.math.maxInt(u32);
    notify(m, .{ .kind = .moab, .number = m.number });
}

pub fn ready(m: *Match) void {
    if (m.data().maps.motions.len != 0) m.maps.motion.ready(m);
    if (m.maps.events.len == 0) return;
    for (m.maps.events, 0..) |p, i| if (p.active) {
        enable(m, i, true);
    };
    for (m.data().maps.events) |event| for (event.steps) |step| if (step.kind == .zone and step.initial) {
        maps.targetZone(m, step.center, step.radius, step.enabled);
    };
    notify(m, .{ .kind = .created, .number = m.number - 1 });
    notify(m, .{ .kind = .reverse, .number = m.number - 1 });
    notify(m, .{ .kind = .after, .number = m.number - 1 });
}
