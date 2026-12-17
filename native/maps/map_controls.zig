//! Controls that deliver simulation signals. A scene click or completed
//! sequence is only available offline. Only a MapGizmo can bind to an
//! observed gizmo ID in the live adapter.
const std = @import("std");
const Match = @import("../sim/match.zig").Match;
const events = @import("map_events.zig");
const gizmos = @import("map_gizmos.zig");
const Text = []const u8;

pub const Control = struct {
    id: i64,
    name: Text,
    areaName: Text = "",
    x: f32,
    y: f32,
    kind: enum { click, sequence, gizmo, projectile },
    price: u32,
    canUse: bool,
    offlineOnly: bool,
    cooldown: u32 = 0,
};

pub const State = struct {
    enabled: bool,
    active: bool = false,
    uses: u32 = 0,
    ready: u32 = 0,
};

pub fn available(m: *const Match, i: usize) bool {
    const control = m.data().maps.controls[i];
    const state = m.maps.controls[i];
    if (!state.enabled or state.ready > m.clock or m.phase != .playing) return false;
    if (control.kind == .projectile) return price(m, i) != 0;
    if (control.kind == .gizmo) return if (gizmos.get(m, i)) |q| q.available(m) else false;
    for (m.data().maps.events, m.maps.events) |event, progress| {
        if (!progress.active or (event.once and progress.count != 0)) continue;
        for (event.triggers, 0..) |t, j| if (t.kind == .click and t.object == control.id and (progress.flags & (@as(u64, 1) << @intCast(j))) == 0) return true;
    }
    return false;
}

pub fn price(m: *const Match, i: usize) u32 {
    if (m.data().maps.controls[i].kind == .projectile)
        return if (m.maps.power.device) |*s| s.price(m) orelse 0 else 0;
    return if (gizmos.get(m, i)) |q| q.price(m) else m.data().maps.controls[i].price;
}

pub fn interact(m: *Match, id: i64) !void {
    for (m.data().maps.controls, 0..) |control, i| {
        if (control.id != id) continue;
        if (!available(m, i)) return error.UnavailableGizmo;
        const cost: f32 = @floatFromInt(price(m, i));
        if (m.cash < cost) return error.InsufficientCash;
        m.cash -= cost;
        if (cost != 0) m.dirty = true;
        if (control.kind == .projectile) return m.maps.power.device.?.upgrade(m);
        if (gizmos.get(m, i)) |q| return q.activate(m);
        m.maps.controls[i].ready = m.clock +| control.cooldown;
        events.notify(m, .{ .kind = .click, .id = control.id, .number = m.number });
        return;
    }
    return error.UnknownMapObject;
}

pub fn observe(m: *const Match, a: std.mem.Allocator) ![]const Control {
    const rows = try a.dupe(Control, m.data().maps.controls);
    for (rows, 0..) |*row, i| {
        row.canUse = available(m, i);
        row.price = price(m, i);
    }
    return rows;
}
