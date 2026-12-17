//! MapGizmo is a separate command path from Unity's click triggers.
//! Workshop devices and train senders count active-round frames.
const std = @import("std");
const Match = @import("../sim/match.zig").Match;
const none = @import("../catalog/model.zig").none;

pub const Spec = struct {
    control: u32,
    kind: enum { motor, core, sender, controller, statue },
    increment: u32 = 0,
    roundCost: u32 = 0,
    tier: u32 = 1,
    speed: f32 = 1,
    shot: u32 = none,
    duration: u32 = 0,
    enabled: []const u32 = &.{},
    disabled: []const u32 = &.{},

    pub fn validate(q: Spec, spec: *const @import("maps.zig").Spec, lanes: usize) !void {
        if (q.control >= spec.controls.len or spec.controls[q.control].kind != .gizmo or q.tier == 0 or q.speed <= 0) return error.InvalidGizmo;
        if (q.kind == .sender and q.shot >= spec.shots.len) return error.InvalidGizmo;
        if ((q.kind == .core or q.kind == .motor) and q.duration == 0) return error.InvalidGizmo;
        for (q.enabled) |lane| if (lane >= lanes) return error.InvalidGizmo;
        for (q.disabled) |lane| if (lane >= lanes) return error.InvalidGizmo;
    }

    // GetActivateCost (WorkshopPowerCore and WorkshopReverseMotor ISIL)
    // bypasses the round tier for the free first activation.
    pub fn price(q: Spec, m: *const Match) u32 {
        const initial = m.data().maps.controls[q.control].price;
        const state = m.maps.controls[q.control];
        return switch (q.kind) {
            .motor, .core => if (state.uses == 0) initial else (1 + (m.spawning() -| 1) / q.tier) *| q.roundCost +| state.uses *| q.increment,
            .sender, .controller => initial +| m.maps.gizmos.trains *| q.increment,
            .statue => initial,
        };
    }

    pub fn available(q: Spec, m: *const Match) bool {
        const s = &m.maps.gizmos;
        return switch (q.kind) {
            .motor, .core => !m.maps.controls[q.control].active,
            .controller => false,
            .sender => m.active and s.train_ready <= m.clock,
            .statue => !s.activated and s.flames[0] != 0 and s.flames[1] != 0 and m.tick <= @min(s.flames[0], s.flames[1]),
        };
    }

    fn toggle(q: Spec, m: *Match, enabled: bool) void {
        m.maps.controls[q.control].active = enabled;
        if (q.kind == .motor) {
            m.maps.gizmos.speed = if (enabled) q.speed else m.data().maps.speed;
        } else {
            // WorkshopPowerCore.Activate / DeActivate (12b8910 / 12b8b00).
            for (q.disabled) |lane| set(m, lane, !enabled);
            for (q.enabled) |lane| set(m, lane, enabled);
            m.maps.reroute = true;
        }
        m.dirty = true;
    }

    pub fn activate(q: Spec, m: *Match) void {
        const s = &m.maps.gizmos;
        const state = &m.maps.controls[q.control];
        state.uses +|= 1;
        switch (q.kind) {
            .motor, .core => {
                q.toggle(m, true);
                state.ready = m.clock +| q.duration;
                s.due = @min(s.due, state.ready);
            },
            .sender => {
                // TrickyTracksTrainController.Process (12b7070) uses >
                // for both delay and cooldown. All three senders share them.
                s.trains +|= 1;
                s.train_ready = m.clock +| m.data().maps.controls[q.control].cooldown +| 1;
                s.train = q.shot;
                s.due = m.clock +| q.duration +| 1;
            },
            .statue => {
                s.activated = true;
                m.maps.power.queue(m);
            },
            .controller => unreachable,
        }
    }
};

pub const State = struct {
    due: u32 = none,
    speed: f32 = 1,
    train: ?u32 = null,
    train_ready: u32 = 0,
    trains: u32 = 0,
    flames: [2]u32 = .{ 0, 0 },
    activated: bool = false,

    pub fn before(s: *State, m: *Match) void {
        s.due = none;
        if (s.train) |index| {
            m.maps.fire.queue(m, index);
            s.train = null;
        }
        for (m.data().maps.gizmos) |q| {
            const state = m.maps.controls[q.control];
            if (!state.active) continue;
            if (state.ready <= m.clock + 1) q.toggle(m, false) else s.due = @min(s.due, state.ready);
        }
    }
};

pub fn get(m: *const Match, index: usize) ?Spec {
    for (m.data().maps.gizmos) |q| if (q.control == index) return q;
    return null;
}

fn set(m: *Match, lane: u32, enabled: bool) void {
    const path = &m.maps.paths[lane];
    path.enabled = enabled;
    path.active = enabled;
}
