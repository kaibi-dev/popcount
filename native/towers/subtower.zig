//! TowerCreateTower, AbilityCreateTower and FindDeploymentLocation.
//! A child has its own transform and weapon cycles. Credit stays with the
//! owner, and references to the child definition point into the catalog.
const std = @import("std");
const specs = @import("../catalog/types/deployments.zig");
const graph = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");
const place = @import("../maps/placement.zig");
const Vec = @import("../core/track.zig").Vec;
const Match = @import("../sim/match.zig").Match;
const Tower = @import("../sim/match.zig").Tower;

// TowerCreateTower creates the permanent phoenix during simulation.
// CreditPopsToParentTower keeps the owner's counters inclusive. The
// phoenix also appears independently in the tower and projectile views.
pub const Phoenix = struct {
    pub const name = "PermaPhoenix";
    pub const ball = "BallOfLightTower";
    pub const slot = 0x200000;

    pos: Vec,
    model_name: []const u8 = name,
    target: ?model.Target = null,
    summoned: ?u32 = null,
    damage: u64 = 0,
    pops: u64 = 0,
    earned: f64 = 0,

    pub fn applies(p: *const graph.Profile) bool {
        const unit = p.permanent orelse return false;
        const aircraft = unit.aircraft orelse return false;
        return aircraft.circle != null;
    }

    // Keep the action ID sequence reserved for player purchases.
    pub fn id(parent: i64) i64 {
        return 0x100000000 + parent;
    }

    pub const summon_base = 0x180000000;

    pub fn key(child: Phoenix, parent: i64) i64 {
        if (child.summoned) |serial| return summon_base + @as(i64, serial);
        return id(parent);
    }

    pub fn weaponOwner(w: model.Weapon, aircraft: anytype) i64 {
        if (w.orbit == null and (w.air >= aircraft.len or aircraft[w.air].circle == null)) return w.owner;
        if (owns(w)) return id(w.owner);
        if (w.slot >= 0x10000000 and w.slot < 0x80000000)
            return summon_base + @as(i64, w.slot & ~@as(u32, 63));
        return w.owner;
    }

    pub fn find(m: *const Match, actor: i64) ?*Live {
        for (m.abilities.children.items) |*c| {
            if (!c.pending and c.phoenix != null and c.phoenix.?.key(c.owner) == actor) return c;
        }
        return null;
    }

    pub fn count(m: *const Match) usize {
        var n: usize = 0;
        for (m.towers.items) |t| if (t.phoenix != null) {
            n += 1;
        };
        for (m.abilities.children.items) |c| if (!c.pending and c.phoenix != null) {
            n += 1;
        };
        return n;
    }

    pub fn owns(w: model.Weapon) bool {
        return w.slot >= slot and w.slot < slot + 64;
    }
};

pub const Landing = specs.Subtower.Landing;

pub fn candidate(q: *const Landing, m: *const Match, pos: Vec) ?Site {
    const footprint = q.shape();
    for (m.towers.items) |t| if (footprint.overlaps(pos, m.data().shop[t.shop].shape, t.pos)) return null;
    if (occupied(m, footprint, pos)) return null;
    const terrain = place.location(m.data().setup.terrain.areas, q.surfaces, 0, footprint, &.{}, pos, .{ .ice = @import("support.zig").frozen(m, pos) }) orelse return null;
    return .{ .pos = pos, .height = terrain.height };
}

// FindValidLocation (1166e10) uses equally spaced samples per ring.
fn locateLanding(q: *const Landing, m: *const Match, origin: Vec) ?Site {
    if (candidate(q, m, origin)) |site| return site;
    const rings: usize = @intFromFloat(@ceil(q.search / q.spacing));
    if (rings <= 1) return null;
    for (1..rings) |i| {
        const ring: f32 = @floatFromInt(i);
        const n: f32 = @ceil((ring * std.math.tau * q.spacing) / q.spacing);
        for (0..@as(usize, @intFromFloat(n))) |j| {
            const angle = @as(f32, @floatFromInt(j)) / n * std.math.tau;
            const d = Vec{ .x = @sin(angle) * ring * q.spacing, .y = @cos(angle) * ring * q.spacing };
            if (candidate(q, m, origin.add(d))) |site| return site;
        }
    }
    return null;
}

pub const Site = struct { pos: Vec, height: f32 };

pub const Orbit = specs.Subtower.Orbit;
pub const Spec = specs.Subtower.Spec;

pub fn locate(q: *const Spec, m: *const Match, t: *const Tower) ?Site {
    var origin = t.pos;
    const landing = q.landing orelse return .{ .pos = origin, .height = t.terrain.height };
    if (m.world) |*w| {
        for (w.data.weapons[0..w.data.firing]) |part| {
            if (part.owner != t.id or part.slot != 0 or part.air == model.none) continue;
            origin = w.aircraft[part.air].pos;
            break;
        }
    }
    return locateLanding(&landing, m, origin);
}

pub const Live = struct {
    spec: *const Spec,
    owner: i64,
    key: u32,
    site: Site,
    birth: u32,
    expires: u32,
    pending: bool,
    phoenix: ?Phoenix = null,
    patterns: []const @import("deployment.zig").Pattern = &.{},
};

pub fn summon(m: *Match, t: *const Tower, spec: *const Spec) !void {
    const site = locate(spec, m, t) orelse return error.NoDeploymentSite;
    const a = &m.abilities;
    const birth = m.clock +| spec.delay;
    // AbilityCreateTower (1121710, 1122660) owns the lifetime of both
    // the circling phoenix and Adora's orbiting Ball of Light.
    const tracked = spec.orbit != null or (spec.aircraft != null and spec.aircraft.?.circle != null);
    try a.children.append(m.storage.allocator(), .{
        .spec = spec,
        .owner = t.id,
        .key = a.next_child,
        .site = site,
        .birth = birth,
        .expires = birth +| spec.duration +| @as(u32, @intFromBool(!tracked and (spec.aircraft == null or m.profile(t).drones == null))),
        .pending = spec.delay != 0,
        .phoenix = if (tracked) .{
            .pos = site.pos,
            .model_name = if (spec.orbit != null) Phoenix.ball else if (Phoenix.applies(m.profile(t))) "LordPhoenix" else "Phoenix",
            .target = t.mode orelse spec.mode,
            .summoned = a.next_child,
        } else null,
    });
    a.next_child +%= 64;
    if (a.next_child >= 0x80000000) a.next_child = 0x10000000;
}

pub fn occupied(m: *const Match, shape: place.Shape, pos: Vec) bool {
    for (m.geraldo.units.items) |*u| if (u.version.radius > 0 and shape.overlaps(pos, .{ .radius = u.version.radius }, u.pos)) return true;
    for (m.abilities.children.items) |c| {
        const site = c.spec.landing orelse continue;
        if (!c.pending and site.blocks and shape.overlaps(pos, site.shape(), c.site.pos)) return true;
    }
    return false;
}

pub fn before(m: *Match, clock: u32) void {
    var list = &m.abilities.children;
    var i: usize = 0;
    while (i < list.items.len) {
        const child = &list.items[i];
        if (child.expires <= clock) {
            _ = list.orderedRemove(i);
            m.dirty = true;
            continue;
        }
        if (child.pending and child.birth <= clock) {
            child.pending = false;
            m.dirty = true;
        }
        i += 1;
    }
}

pub fn limit(m: *const Match, end: u32) u32 {
    var stop = end;
    for (m.abilities.children.items) |c| {
        const due = if (c.pending) c.birth else c.expires;
        stop = @min(stop, m.tick +| (due -| m.clock -| 1));
    }
    return stop;
}
