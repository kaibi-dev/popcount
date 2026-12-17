//! Unity scene projectiles do not appear in GameModel.towers. Resolve
//! their components into the same attack records used by tower ingestion.
const scene = @import("scene.zig");
const data = @import("data.zig");
const out = @import("output.zig");
const Map = scene.Map;
const Node = out.Node;
const Text = out.Text;
const eq = @import("source.zig").eq;
const flag = data.truth;
const id = data.id;

fn frames(r: Node, field: Text) !u32 {
    const seconds = try r.read(f32, field);
    return @intFromFloat(@import("../catalog/model.zig").roundEven(seconds * 60));
}

pub fn position(m: *Map, row: Node) ![3]f32 {
    const key = try id(row.get("position"));
    const xyz = try m.world(try m.transform(key), null);
    return .{ xyz[0], -xyz[2], xyz[1] };
}

fn emission(m: *Map, row: Node) !void {
    const key = try id(row.get("emission"));
    const kind = m.scene.components.get(key) orelse return error.MissingMapEmission;
    if (!eq(kind, "SingleEmission")) try m.issue(kind);
}

fn payload(m: *Map, key: i64, depth: u8, shared: bool) anyerror!Node {
    if (depth > 2) return error.InvalidMapWeapon;
    const a = m.a;
    const p = if (shared) m.scene.shared.get(key) orelse return error.MissingMapProjectile else try m.scene.get(key);
    var row = try out.node(a, .{
        .projectileRadius = try p.read(f32, "radius"),
        .pierce = try p.read(f32, "pierce"),
        .maxPierce = try p.read(f32, "maxPierce"),
        .keepEmpty = try flag(p, "ignorePierceExhaustion"),
        .ignoreBlockers = try flag(p, "ignoreBlockers"),
        .pointCollision = try flag(p, "usePointCollisionWithBloons"),
        .collisionNeedsSight = try flag(p, "canCollisionBeBlockedByMapLos"),
        .damage = 0,
        .camo = true,
        .stationary = true,
        .throughWalls = true,
    });
    var slow = Node{};
    var adjustments = out.array(a);
    const components = if (shared) try p.items("behaviors") else try (try m.gameObject(key)).items("m_Component");
    for (components) |ref| {
        const k = try id(if (shared) ref else ref.get("component"));
        const kind = if (shared) m.scene.shared_classes.get(k) orelse return error.UnknownMapProjectile else m.scene.components.get(k) orelse continue;
        const r = if (shared) m.scene.shared.get(k) orelse return error.MissingMapProjectile else try m.scene.get(k);
        if (r.has("m_Enabled") and !try flag(r, "m_Enabled")) continue;
        if (eq(kind, "Damage")) {
            const explosion = r.get("damageType").is("Explosion");
            if (!explosion and !r.get("damageType").is("Normal")) try m.issue("Map damage type");
            try out.extend(a, &row, .{
                .damage = out.integral(try r.read(f32, "damage")),
                .immune = @as(u32, if (explosion) 2 else 0),
                .distribute = if (shared) try flag(r, "distributeToChildren") else r.get("distributeToChildren").is("true"),
                .ignoreMultipliers = try flag(r, "ignoreDamageMultipliers"),
            });
        } else if (eq(kind, "Age")) {
            try out.extend(a, &row, .{ .lifespanFrames = try frames(r, "lifespan"), .persistRounds = try r.read(u32, "rounds"), .absoluteAge = !try flag(r, "useRoundTime") });
        } else if (eq(kind, "FilterInvisible")) {
            try out.put(a, &row, "camo", !r.get("isActive").is("true"));
        } else if (eq(kind, "FilterMoab")) {
            try out.put(a, &row, "collisionFilter", .{ .moab = !try flag(r, "flip") });
        } else if (eq(kind, "FilterAllExceptTarget")) {
            try out.put(a, &row, "filters", .{"FilterAllExceptTargetModel"});
        } else if (eq(kind, "DamageModifierForBloonType")) {
            try out.put(a, &row, "modifiers", .{.{
                .tags = .{try r.str("bloonType")},
                .matchId = true,
                .exact = !r.get("includeChildTypes").is("true"),
                .mustIncludeAllTags = false,
                .ignoreTag = false,
                .applyOverMaxDamage = false,
                .damageMultiplier = try r.read(f32, "multiplier"),
                .damageAddative = try r.read(f32, "additive"),
            }});
        } else if (eq(kind, "DamageModifierForRound")) {
            // GetDamageAdditive (fda120) uses min(roundCap, currentRound).
            // The shipped bomb component has a zero cap despite its +3 field.
            const cap = try r.read(u32, "roundCap");
            if (cap > 0 and cap < 9999999) try m.issue("Map damage round cap");
            if (cap >= 9999999) try out.put(a, &row, "roundDamage", out.integral(try r.read(f32, "damagePerRound")));
        } else if (eq(kind, "Slow")) {
            slow = try out.node(a, .{
                .kind = "SlowModel",
                .id = try r.str("mutationId"),
                .frames = try frames(r, "lifespan"),
                .speed = try r.read(f32, "multiplier"),
                .layers = try r.read(u32, "layers"),
                .moabs = true,
                .after = try flag(r, "applyAfterDamage"),
            });
        } else if (eq(kind, "SlowModifierForTag")) {
            try out.add(a, &adjustments, .{ .tags = .{try r.str("tagValue")}, .override = try frames(r, "lifespanOverride") });
        } else if (eq(kind, "TrackTarget")) {
            try out.put(a, &row, "seek", .{
                .distance = try r.read(f32, "distance"),
                .lifetimeRange = try flag(r, "useLifetimeAsDistance"),
                .retarget = try flag(r, "trackNewTargets"),
                .always = try flag(r, "constantlyAquireNewTarget"),
                .angle = if (try flag(r, "ignoreSeekAngle")) @as(f32, 360) else try r.read(f32, "maxSeekAngle"),
                .turnRate = try r.read(f32, "turnRate"),
                .expire = try flag(r, "expireOnContactTarget"),
            });
        } else if (eq(kind, "FollowPathProjectile")) {
            if (!try flag(r, "destroyAtEndOfPath")) try m.issue("Map projectile path continuation");
            try out.extend(a, &row, .{ .stationary = false, .projectileSpeed = try r.read(f32, "speed") });
        } else if (eq(kind, "TravelStrait")) {
            const speed = try r.read(f32, "speed");
            const lifetime = try r.read(f32, "range") / speed;
            try out.extend(a, &row, .{ .stationary = false, .projectileSpeed = speed, .lifespan = lifetime, .lifespanFrames = out.ticks(lifetime, 0.5) });
        } else if (eq(kind, "CreateProjectileOnContact")) {
            try emission(m, r);
            try out.put(a, &row, "triggers", .{.{
                .kind = "CreateProjectileOnContactModel",
                .shot = try payload(m, try id(r.get("projectile")), depth + 1, shared),
                .atBloon = !try flag(r, "dontCreateAtBloon"),
                .passHits = try flag(r, "passOnCollidedWith"),
                .every = 1,
                .count = 1,
                .cooldown = 0,
                .useRotation = try flag(r, "passOnDirectionToContact"),
            }});
        } else if (eq(kind, "ClearHitBloons")) {
            try out.put(a, &row, "clearHits", try frames(r, "interval"));
        } else if (eq(kind, "RefreshPierce")) {
            try out.put(a, &row, "refresh", try frames(r, "refreshInterval"));
        } else if (!eq(kind, "Projectile") and !eq(kind, "ProjectileFilter") and !eq(kind, "SingleEmission") and !eq(kind, "Effect") and !eq(kind, "CreateSoundOnProjectileCollision") and !eq(kind, "CreateEffectOnContact")) try m.issue(kind);
    }
    if (slow.exists()) {
        try out.put(a, &slow, "adjustments", adjustments);
        try out.put(a, &row, "mutations", .{slow});
    }
    return row;
}

// TrickyTracksTrainSender.GetTrainTrackPointsArray negates x and z,
// then CreateTrain (12b6450) converts x back to simulation coordinates.
pub fn train(m: *Map, controller: Node, sender: Node) !usize {
    const index = (try m.shots.list()).len;
    const ref = controller.get("projectile");
    if (try ref.read(i32, "m_FileID") != 2) return error.MissingMapProjectile;
    var attack = try payload(m, try id(ref), 0, true);
    const marks = try m.nodes(try m.transform(try id(sender.get("path"))), 0);
    if (marks.len < 2) return error.InvalidRoute;
    const start = marks[0].xyz;
    const curve = try m.a.alloc([2]f32, marks.len);
    var distance: f32 = 0;
    for (marks, curve, 0..) |mark, *p, i| {
        p.* = .{ mark.xyz[0] - start[0], start[2] - mark.xyz[2] };
        if (i > 0) {
            const x = p[0] - curve[i - 1][0];
            const y = p[1] - curve[i - 1][1];
            distance += @sqrt(x * x + y * y);
        }
    }
    const step = try attack.read(f32, "projectileSpeed") * @as(f32, 1.0 / 60.0);
    if (step <= 0 or distance == 0) return error.InvalidRoute;
    // KeepEmpty lets the train survive a spent collision budget. Limit
    // the age to the end of its authored route even when pierce is retained.
    try out.extend(m.a, &attack, .{ .curve = curve, .lifespanFrames = @as(u32, @intFromFloat(@ceil(distance / step))) });
    try out.add(m.a, &m.shots, .{ .attack = attack, .position = [3]f32{ start[0], -start[2], start[1] } });
    return index;
}

pub fn action(m: *Map, r: Node, list: *Node, replace: bool) !void {
    const index = (try m.shots.list()).len;
    const key = try id(r.get(if (replace) "newProjectile" else "projectile"));
    var attack = try payload(m, key, 0, false);
    if (replace) {
        try out.add(m.a, &m.shots, .{ .attack = attack, .position = [3]f32{ 0, 0, 0 } });
        try out.add(m.a, list, .{ .kind = "replace", .target = try id(r.get("mapEvent")), .period = index });
        return;
    }
    try emission(m, r);
    const priority = try r.str("targetPriority");
    if (priority.len != 0 and !eq(priority, "Strong")) try m.issue("Map target priority");
    try out.put(m.a, &attack, "attackRange", try r.read(f32, "targetRange"));
    try out.add(m.a, &m.shots, .{
        .attack = attack,
        .position = try position(m, r),
        .delay = try frames(r, "delay"),
        .direction = if (try flag(r, "setDirection")) try r.read(f32, "emitRotationDegrees") else 0,
        .targeted = priority.len != 0,
        .roundDamage = try attack.value(u32, "roundDamage", 0),
    });
    try out.add(m.a, list, .{ .kind = "fire", .target = index });
}
