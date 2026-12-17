//! TowerCreateTower, AbilityCreateTower and FindDeploymentLocation.
//! A child has its own transform and weapon cycles. Credit stays with the
//! owner, and references to the child definition point into the catalog.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const air = @import("air/air.zig");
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
    pub const slot = 0x200000;

    pos: Vec,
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

    pub fn count(m: *const Match) usize {
        var n: usize = 0;
        for (m.towers.items) |t| if (t.phoenix != null) {
            n += 1;
        };
        return n;
    }

    pub fn owns(w: model.Weapon) bool {
        return w.slot >= slot and w.slot < slot + 64;
    }
};

pub const Landing = struct {
    radius: f32,
    spacing: f32,
    search: f32,
    blocks: bool = true,
    surfaces: []const place.Surface,

    fn shape(q: *const Landing) place.Shape {
        return .{ .radius = q.radius };
    }

    pub fn candidate(q: *const Landing, m: *const Match, pos: Vec) ?Site {
        const footprint = q.shape();
        for (m.towers.items) |t| if (footprint.overlaps(pos, m.data().shop[t.shop].shape, t.pos)) return null;
        if (occupied(m, footprint, pos)) return null;
        const terrain = place.location(m.data().setup.terrain.areas, q.surfaces, 0, footprint, &.{}, pos, .{ .ice = @import("support.zig").frozen(m, pos) }) orelse return null;
        return .{ .pos = pos, .height = terrain.height };
    }

    // FindValidLocation (1166e10) uses equally spaced samples per ring.
    fn locate(q: *const Landing, m: *const Match, origin: Vec) ?Site {
        if (q.candidate(m, origin)) |site| return site;
        const rings: usize = @intFromFloat(@ceil(q.search / q.spacing));
        if (rings <= 1) return null;
        for (1..rings) |i| {
            const ring: f32 = @floatFromInt(i);
            const n: f32 = @ceil((ring * std.math.tau * q.spacing) / q.spacing);
            for (0..@as(usize, @intFromFloat(n))) |j| {
                const angle = @as(f32, @floatFromInt(j)) / n * std.math.tau;
                const d = Vec{ .x = @sin(angle) * ring * q.spacing, .y = @cos(angle) * ring * q.spacing };
                if (q.candidate(m, origin.add(d))) |site| return site;
            }
        }
        return null;
    }
};

pub const Site = struct { pos: Vec, height: f32 };

pub const Orbit = struct { radius: f32, turn: f32, offset: Vec };

pub const Spec = struct {
    orbit: ?Orbit = null,
    weapons: []const graph.Weapon,
    aircraft: ?air.Config,
    mode: model.Target,
    duration: u32,
    delay: u32 = 0,
    landing: ?Landing = null,
    height: f32,

    pub fn validate(q: *const Spec, d: *const graph.Definition) !void {
        if (q.weapons.len == 0 or q.weapons.len > 64 or q.duration > model.max_frames or q.delay > model.max_frames) return error.InvalidChild;
        if (q.aircraft) |cfg| _ = try cfg.setup(q.mode, .{}, 0, &.{}, 0);
        if (q.landing) |p| {
            if (p.radius <= 0 or p.spacing <= 0 or p.search <= 0 or p.search / p.spacing > 64 or
                p.surfaces.len != d.setup.terrain.areas.len or q.aircraft != null) return error.InvalidLanding;
        }
        for (q.weapons) |w| {
            if (w.attack >= d.setup.attacks.len or w.gate != model.none and w.gate >= d.setup.attacks.len) return error.InvalidWeapon;
            if (d.setup.attacks[w.attack].airborne and q.aircraft == null) return error.InvalidAircraft;
        }
    }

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
        return landing.locate(m, origin);
    }
};

pub const Live = struct {
    spec: *const Spec,
    owner: i64,
    key: u32,
    site: Site,
    birth: u32,
    expires: u32,
    pending: bool,
    patterns: []const @import("deployment.zig").Pattern = &.{},
};

pub fn summon(m: *Match, t: *const Tower, spec: *const Spec) !void {
    const site = spec.locate(m, t) orelse return error.NoDeploymentSite;
    const a = &m.abilities;
    const birth = m.clock +| spec.delay;
    try a.children.append(m.storage.allocator(), .{
        .spec = spec,
        .owner = t.id,
        .key = a.next_child,
        .site = site,
        .birth = birth,
        .expires = birth +| spec.duration +| 1,
        .pending = spec.delay != 0,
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
