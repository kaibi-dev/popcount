//! Translate launch and flight parameters to per-frame units. Preserve
//! intermediate f32 rounding when converting speeds and accelerations.
const std = @import("std");
const json = @import("json.zig");
const Node = json.Node;
const Allocator = std.mem.Allocator;
const flight = @import("../catalog/types/flight.zig");
const Attack = @import("../catalog/model.zig").Attack;
pub const step: f32 = 1.0 / 60.0;

fn speed(x: Node) !f32 {
    return @floatCast(try x.number(f64) * step);
}

fn path(a: Allocator, rows: Node) !flight.Polyline {
    const pts = try rows.decode(a, []const [2]f32);
    if (pts.len < 2 or pts.len > 100000) return error.InvalidCurve;
    const d = try a.alloc(f32, pts.len);
    d[0] = 0;
    for (pts[1..], 0..) |p, i| {
        const dx = p[0] - pts[i][0];
        const dy = p[1] - pts[i][1];
        d[i + 1] = d[i] + @sqrt(dx * dx + dy * dy);
    }
    if (d[d.len - 1] <= 0) return error.InvalidCurve;
    return .{ .points = pts, .marks = d };
}

pub fn arrival(a: Allocator, n: Node) !?flight.Arrival {
    if (!n.exists()) return null;
    return try n.record(a, flight.Arrival, .{ .collide = try n.flag("collide"), .follow = try n.flag("follow"), .rotate = try n.flag("rotate") });
}

// ClearHitBloons.Process (fc25a0) runs once per tick even when the
// interval truncates to zero. Only absence disables the runtime clock.
pub fn clearInterval(r: Node) !u32 {
    const frames = r.get("clearHits");
    return if (frames.exists()) @max(1, try frames.number(u32)) else 0;
}

pub fn apply(a: Allocator, r: Node, x: *Attack, slots: *@import("../catalog/model.zig").AttackBehavior.Builder) !void {
    x.clear = try clearInterval(r);
    x.check_eject = try r.flag("checkEject");
    // Projectile.HasValidBloonCollision (fb2770) gates only positive delays.
    x.collision_interval = @intCast(@max(0, try r.value(i32, "interval", 0)));
    try r.assign(a, x, .{
        .burst = "burst",
        .interval = "burstInterval",
        .inherit_camo = "inheritCamo",
        .mount = "mount",
        .bearing = "bearing",
        .airborne = "fromAir",
        .continuous = "fireWithoutTarget",
        .collidable = "collidable",
        .contact_delay = "contactDelay",
        .persist = "persistRounds",
        .absolute_age = "absoluteAge",
        .remove = "removeMutators",
        .refresh = "refresh",
        .owner_required = "ownerRequired",
        .pierce_point = "pointCollision",
        .at_target = "atTarget",
        .override_distribution = "overrideDistribution",
    });
    try r.assign(a, slots, .{
        .orbit_display = "orbitDisplay",
        .markers = "markers",
        .post_bearing = "postBearing",
        .enables = "enables",
        .requires = "requires",
        .view = "view",
        .view_offset = "viewOffset",
        .view_refresh = "viewRefresh",
        .spread_markers = "spreadMarkers",
        .spin = "spin",
        .over_track = "overTrack",
        .delayed = "delayed",
        .random_range = "randomRange",
        .dispersion = "dispersion",
        .turn = "turnRate",
        .aim_height = "aimHeight",
        .hold = "holdFrames",
        .random_rotation = "randomRotation",
        .parallel = "parallel",
        .display_on_emit = "displayOnEmit",
        .bounce = "bounce",
        .rebound = "rebound",
        .border = "borderRebound",
        .screen_edge = "screenEdge",
        .rotation_cone = "rotationCone",
        .submerged = "submerged",
        .instant_position = "instantPosition",
        .inner_ring = "innerRing",
        .pool_every = "poolEvery",
        .random_age = "randomAge",
        .curvy = "curvy",
        .size_growth = "sizeGrowth",
        .damage_growth = "damageGrowth",
    });
    // Legacy exports flattened the angle filter and projectile timers
    // into one field. The filter's interval never grants RefreshPierce.
    if (r.has("view") and !r.has("viewRefresh")) {
        slots.view_refresh = x.refresh;
        if (!try r.get("behaviors").hasString("RefreshPierceModel")) x.refresh = 0;
    }
    if (slots.orbit_display) |*o| o.projectile = try a.dupe(u8, o.projectile);
    // CollisionChecker.Process (1271b20) skips these projectiles even
    // when canCollideWithBloons is set. Direct hits still call strike.
    if (try r.flag("dontUseCollisionChecker")) x.collidable = false;
    x.only_target = try r.get("filters").hasString("FilterAllExceptTargetModel");
    if (slots.delayed) |q| if (q[0] == 0 or q[0] > 1000) return error.InvalidBurst;
    if (x.continuous and !(slots.submerged orelse false) and !x.airborne and !r.has("carrier") and slots.spin == 0 and !try r.flag("orbit") and !r.get("attackName").is("AttackModel_SabotageAttack_") and !r.get("attackName").is("AttackModel_OrbitAttack_") and !r.get("attackName").is("AttackModel_CamoRemovalAttack_")) return error.UnsupportedEmission;
    if (x.burst > 1 and x.interval == 0) return error.InvalidBurst;
    const spread = r.get("spread");
    if (spread.exists()) {
        slots.spread = try spread.record(a, @import("../catalog/model.zig").Spread, .{
            .plain = try spread.flag("plain"),
            .jitter = try spread.read(?f32, "jitter"),
            .offset = try spread.value(f32, "offset", 0),
            .eject = try spread.value(f32, "eject", 0),
            .speed = try spread.get("speed").decode(a, ?[2]f32),
        });
    }
    if (r.get("trackOffset").exists()) {
        slots.supply = .{ .offset = try r.read(f32, "trackOffset"), .active = try r.flag("onlyActivePaths"), .closest = try r.flag("closest"), .select = try r.flag("selectPoint"), .point_only = try r.flag("pointOnly"), .fallback = try r.flag("trackFallback") };
    }
    slots.arrival = try arrival(a, r.get("arrival"));
    const seek = r.get("seek");
    if (seek.exists()) {
        const q = seek.get("pursuit");
        const follow: ?flight.Pursuit = if (q.exists()) try q.record(a, flight.Pursuit, .{
            .minimum = try speed(q.get("minimum")),
            .maximum = try speed(q.get("maximum")),
            .acceleration = try speed(q.get("acceleration")),
            .duration = try q.read(u32, "frames"),
        }) else null;
        if (follow) |p| {
            // TravelStrait.Process (101c890) moves first if present. The
            // pursuit controller (fab520) owns the second displacement and
            // can expire the projectile before the straight lifetime ends.
            if (p.duration == 0 or p.minimum < 0 or p.maximum < p.minimum or p.acceleration < 0) return error.InvalidPursuit;
            x.step = if (try r.get("behaviors").hasString("TravelStraitModel")) try r.read(f32, "speedFrames") else 0;
            x.lifetime = @min(x.lifetime, p.duration);
        }
        if (follow == null and try seek.value(u32, "delay", 0) > 0) return error.InvalidPursuit;
        slots.seek = try seek.record(a, flight.Seek, .{
            .lifetime_range = try seek.flag("lifetimeRange"),
            .max_angle = try seek.read(f32, "angle"),
            .turn = try seek.read(f32, "turnRate") * @as(f32, if (follow != null) 1 else step),
            .turn_time = try seek.value(f32, "time", 0),
            .pursuit = follow,
        });
    }
    const curve = r.get("curve");
    if (curve.exists()) slots.curve = .{
        .path = try path(a, if (curve.has("path")) curve.get("path") else curve),
        .ease = if (curve.get("ease").exists()) try path(a, curve.get("ease")) else null,
        .exit_step = try r.value(f32, "curveStep", 0),
    };
    const pool = r.get("pool");
    if (pool.exists()) slots.pool = .{
        .age = try (try pool.at(0)).number(u32),
        .extra = try (try pool.at(1)).number(u32),
        .radius = try (try pool.at(2)).number(f32),
        .pierce = try (try pool.at(3)).number(f32),
    };
    const fall = r.get("fall");
    if (fall.exists()) slots.fall = .{
        .duration = try (try fall.at(0)).number(f32),
        .offset = @floatCast(try (try fall.at(1)).number(f64) + 2),
        .expire = try (try fall.at(2)).scalar(bool),
    };
    const slowdown = r.get("slowdown");
    if (slowdown.exists()) slots.deceleration = .{ try speed(slowdown.get("minimum")), try speed(slowdown.get("decrease")), try slowdown.read(f32, "distance"), try slowdown.read(f32, "reduction") };
    const accel = r.get("accelerate");
    if (accel.exists()) {
        const sign: f32 = if (try (try accel.at(4)).scalar(bool)) -1 else 1;
        slots.acceleration = .{ sign * try speed(try accel.at(0)) * step, try speed(try accel.at(1)), sign * try speed(try accel.at(2)) * step, try speed(try accel.at(3)) };
    }
}
