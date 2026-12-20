//! Phayze. The immunity timer, portal and jump are separate behaviors.
//! The portal stays at the pre-dash location until the next skull.
const std = @import("std");
const model = @import("../catalog/model.zig");
const Actor = @import("state.zig").Actor;
const Portal = @import("spec.zig").Portal;
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const emit = @import("emission.zig");

pub fn begin(w: *World, b: *Bloon, s: *Actor, q: Portal) void {
    // GenerateShieldAction.OnSpawn (1369250), TimeTrigger (13782a0).
    s.portal.camo_tag = camoTag(w);
    s.armour = q.shield;
    s.speed = q.shield_speed;
    s.portal.throw = w.clock +| q.throw_interval;
    suppress(w, b, s, q);
}

// TogglePhayzeTimerEffects (135cdc0), RestoreCamo (135caf0).
fn suppress(w: *World, b: *Bloon, s: *Actor, q: Portal) void {
    b.revealed = false;
    s.next = w.clock +| q.interval;
    s.portal.restore = w.clock +| q.restore;
    s.portal.suppressed = true;
    w.boss.refresh(w);
}

pub fn redirect(w: *World, b: *Bloon) void {
    for (w.boss.actors.items) |*s| {
        const d = s.portal.redirect orelse continue;
        if (s.bloon(w)) |boss| {
            b.path = boss.path;
            emit.position(w, b, d);
            return;
        }
    }
}

pub fn skull(w: *World, b: *Bloon, s: *Actor, q: Portal) void {
    s.speed = 0;
    s.setInvulnerable(w, b, true);
    s.portal.redirect = b.distance;
    s.armour = q.shield;
    s.release = w.clock +| q.delay;
    w.boss.refresh(w);
}

// AddCamoMutator.Mutate (14b59b0) adds the tag as well as isCamo.
fn camoTag(w: *const World) u64 {
    for (w.boss.info, 0..) |info, i| {
        if (std.mem.eql(u8, info.name, "Red")) return w.data.layers[camo(w, @intCast(i))].tags & ~w.data.layers[i].tags;
    }
    return 0;
}

fn camo(w: *const World, original: u32) u32 {
    const id = w.boss.info[original].name;
    for (w.boss.info, 0..) |t, i| {
        if (t.name.len == id.len + 4 and std.mem.startsWith(u8, t.name, id) and std.mem.endsWith(u8, t.name, "Camo")) return @intCast(i);
    }
    return original;
}

// ThrowBloonsAction (1332f60) retargets track distance immediately.
// MoveToBoss (13589e0, 1358dc0) then moves the visual/collision position
// in XYZ at the new model's speed until within three ordinary steps.
pub fn glide(w: *World, b: *Bloon) bool {
    if (b.hp == 0 or !b.gliding) return false;
    const geometry = @import("../bloons/geometry.zig");
    const bloon = @import("../bloons/bloon.zig");
    const to = w.data.paths[b.path].point(w.caches[b.path], b.distance);
    const z = geometry.trackHeight(b, w);
    const dz = z - geometry.height(b, w);
    const speed = bloon.speedFrames(b, w.data.layers[b.layer]);
    const reach = speed * 3;
    if (to.sub(b.pos).len2() + dz * dz > reach * reach) {
        _ = bloon.approach(b, w, to, z, speed * b.wind_step, true);
        return true;
    }
    b.gliding = false;
    b.wind_step = 0;
    return false;
}

// MoveToBoss.Attatched (13589e0) draws an offset for each attachment,
// including a newly published sibling. Keep the same-path arithmetic order.
fn destination(w: *World, b: *Bloon, boss: *const Bloon, q: Portal) void {
    const d = w.rng.single() * (q.throw_max - q.throw_min) + q.throw_min;
    const distance = if (b.path == boss.path) b.distance + ((boss.distance - b.distance) + d) else boss.distance + d;
    b.path = boss.path;
    b.distance = @min(distance, w.data.paths[b.path].length);
}

pub fn inherit(w: *World, child: *Bloon) !void {
    for (w.boss.actors.items) |*s| {
        if (s.spec(w).behavior != .Phayze) continue;
        if (s.bloon(w)) |boss| {
            destination(w, child, boss, s.spec(w).behavior.Phayze);
            try w.process_list.register(.{ .glide = child.id });
            return;
        }
    }
}

fn throwFollowers(w: *World, b: *const Bloon, q: Portal) !void {
    var order = w.factoryOrder();
    while (order.next()) |i| {
        const other = &w.bloons.items[i];
        if (other.hp == 0 or other.id == b.id or other.offTrack() or other.distance > b.distance + q.throw_min) continue;
        if (w.data.layers[other.layer].is_boss) continue;
        if (q.add_camo and !w.data.layers[other.layer].camo) other.changeLayer(w.data.layers, camo(w, other.layer), false);
        const old_z = @import("../bloons/geometry.zig").height(other, w);
        destination(w, other, b, q);
        other.wind_step = q.throw_speed;
        if (other.wind_step > 0) {
            try w.process_list.register(.{ .glide = other.id });
            other.gliding = true;
            other.landing = w.clock +| 1;
            other.altitude = old_z;
        }
    }
}

pub fn advance(w: *World, b: *Bloon, s: *Actor, q: Portal) !void {
    // UpdateShieldSpeed (135d2a0) runs after the boss movement delegate.
    if (s.armour == 0 and s.portal.dash_to == null and s.release == model.none) s.speed = 1;
    if (w.clock >= s.next) suppress(w, b, s, q);
    if (w.clock >= s.portal.restore) {
        s.portal.restore = model.none;
        s.portal.suppressed = false;
        w.boss.refresh(w);
    }
    if (w.clock >= s.portal.throw) {
        try throwFollowers(w, b, q);
        s.portal.throw = w.clock +| q.throw_interval;
    }
    // DashForwardsAction (13659e0, 1365b80) compares PercThroughMap,
    // including linked paths. The shield's own speed mutator stacks.
    if (w.clock >= s.release) {
        s.portal.dash_to = w.data.paths[b.path].progress(b.distance) + q.distance;
        s.speed = q.dash * if (s.armour == 0) @as(f32, 1) else q.shield_speed;
        s.release = model.none;
    }
    if (s.portal.dash_to) |to| {
        if (w.data.paths[b.path].progress(b.distance) >= to) {
            s.setInvulnerable(w, b, false);
            s.portal.dash_to = null;
            s.speed = if (s.armour == 0) 1 else q.shield_speed;
        }
    }
}
