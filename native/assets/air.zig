//! Air movement patterns are attached to individual attacks, while the
//! movement integrator belongs to the tower's AirUnit model.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;

fn pattern(t: Record, key: Text) !?Record {
    var it = try t.list();
    while (try it.next()) |q| if (q.has("weapons") and try q.behavior(key) != null) return q;
    return null;
}
fn first(t: Record, key: Text) !?Record {
    const attack = try pattern(t, key) orelse return null;
    return attack.behavior(key);
}

pub fn motion(a: std.mem.Allocator, t: Record, unit: Record) !Node {
    const m = try unit.only("behaviors") orelse return .{};
    if (unit.truth("blocksPlacement")) return .{};
    if (m.is("RosaliaMovementModel")) return out.node(a, .{
        .kind = "jet",
        .speed = m.value("maxSpeed"),
        .turn = m.value("rotationSpeed"),
        .jet = .{
            .force = m.value("movementForceStart"),
            .end = m.value("movementForceEnd"),
            .slow = m.value("slowdownRadiusMax"),
            .minimum = m.value("minVelocityCapScale"),
            .idle = m.value("noTargetSlowdownDistance"),
            .decay = m.value("noTargetVelocityScale"),
            .lead = m.value("pursuitDistance"),
            .up = try m.frames("jumpUpTime"),
            .down = try m.frames("jumpDownTime"),
            .jump = m.value("jumpSpeedScale"),
        },
    });
    if (m.is("FighterMovementModel")) {
        const pilot = try pattern(t, "FighterPilotPatternFirstModel") orelse return .{};
        const gate = try pilot.behavior("AttackFilterModel");
        const angle = if (gate) |q| try q.find("filters", "FilterTargetAngleModel") else null;
        return out.node(a, .{ .kind = "fighter", .speed = m.value("maxSpeed"), .turn = m.value("turningSpeed"), .fighter = .{
            .trigger = m.value("minDistanceToTargetBeforeFlyover"),
            .flyover = m.value("distanceOfFlyover"),
            .view = if (angle) |q| q.value("fieldOfView") else graph.Value{ .int = 360 },
        } });
    }
    const patrol = try first(t, "PatrolPointsSettingModel");
    if (m.is("HoverMovementModel")) {
        const p = patrol orelse return .{};
        return out.node(a, .{ .kind = "hover", .speed = m.value("maxSpeed"), .turn = m.value("maxTurnSpeed"), .hover = .{
            .minimum = m.value("minSpeed"),
            .min_turn = m.value("minTurnSpeed"),
            .decelerate = m.value("decelerateAngle"),
            .accel = m.value("acceleration"),
            .brake = m.value("deceleration"),
            .limited = m.value("stayInTowerRange"),
            .patrol = p.value("pointSwitchDistanceSquared"),
            .lock = p.value("lockToInsideTowerRange"),
            .speed = m.value("chargeSpeedMultiplier"),
            .suction = m.value("chargeSuctionRateMultiplier"),
            .radius = m.value("chargeRadius"),
            .cooldown = try m.frames("chargeCooldown"),
            .refresh = try m.frames("chargeRefreshAfterLeak"),
            .red = m.value("speedBoostPerRedPopped"),
            .rainbow = m.value("speedBoostPerRainbowPopped"),
            .bfb = m.value("speedBoostPerBfbPopped"),
            .cap = m.value("speedBoostMax"),
            .duration = try m.frames("speedBoostDuration"),
            .terrain = m.value("terrainSpeedModifier"),
        } });
    }
    if (m.is("PathMovementModel")) {
        var paths = out.object();
        var attacks = try t.list();
        while (try attacks.next()) |q| {
            if (!q.has("weapons")) continue;
            var it = try q.list();
            while (try it.next()) |p| {
                if (p.is("CirclePatternModel")) try out.put(a, &paths, "Circle", .{ p.value("radius"), p.value("radius"), p.value("reverse") });
                if (p.is("FigureEightPatternModel")) try out.put(a, &paths, if (p.truth("rotated")) "FigureEight" else "FigureInfinite", .{ p.value("radius"), p.value("radius"), false });
                if (p.is("CenterElipsePatternModel")) try out.put(a, &paths, "Centered", .{ p.value("widthRadius"), p.value("heightRadius"), p.value("reverse") });
            }
        }
        if (!paths.nonempty()) return .{};
        return out.node(a, .{
            .kind = "plane",
            .paths = paths,
            .speed = m.value("speed"),
            .turn = m.value("rotation"),
            .catchUp = m.value("catchUpSpeed"),
            .takeOff = m.value("takeOffTime"),
            .exponent = m.value("takeOffExponent"),
        });
    }
    if (m.is("HeliMovementModel")) {
        const pursue = try first(t, "PursuitSettingModel") orelse try first(t, "PursuitSettingCustomModel");
        return out.node(a, .{
            .kind = "heli",
            .pursuit = if (pursue) |q| q.value("pursuitDistance") else null,
            .@"switch" = if (patrol) |p| p.value("pointSwitchDistance") else graph.Value{ .int = 0 },
            .speed = m.value("maxSpeed"),
            .strafe = m.value("strafeDistance"),
            .turn = m.value("rotationSpeed"),
            .repelRadius = m.value("otherHeliRepulsionRange"),
            .repelForce = m.value("otherHeliRepulsonForce"),
            .force = m.value("movementForceStart"),
            .endForce = m.value("movementForceEnd"),
            .slow = m.value("slowdownRadiusMax"),
            .stop = m.value("slowdownRadiusMin"),
            .minimum = m.value("minVelocityCapScale"),
            .tilt = m.value("destinationYOffset"),
        });
    }
    return .{};
}

pub fn deploy(c: *const Compiler, child: Record) !Node {
    const a = c.a;
    var profile = try c.tower(child);
    if (child.value("baseId").is("GenieBottle")) try out.put(a, &profile, "targets", [_]Text{"FigureEight"});
    if (child.value("baseId").is("WererabbitTower")) {
        try out.put(a, &profile, "targets", [_]Text{"First"});
        for (try out.rows(&profile, "attacks")) |*attack| for (try out.rows(attack, "weapons")) |*w| {
            if (!w.get("emission").is("WererabbitEmissionModel")) return error.UnknownRabbitEmission;
            try out.extend(a, w, .{ .emission = "SingleEmissionModel", .atTarget = true });
        };
    }
    if (try child.behavior("PathMovementFromScreenCenterModel")) |m| {
        const path = try first(child, "PathMovementFromScreenCenterPatternModel") orelse return error.MissingPattern;
        try out.put(a, &profile, "targets", [_]Text{"First"});
        try out.put(a, try out.field(&profile, "traits"), "air", .{ .kind = "circle", .speed = m.value("speed"), .turn = 0.1, .radius = path.value("radius") });
        for (try out.rows(&profile, "attacks")) |*attack| for (try out.rows(attack, "weapons")) |*w| {
            if (!w.get("weaponBehaviors").exists()) try out.put(a, w, "weaponBehaviors", out.array(a));
            try out.append(a, w, "weaponBehaviors", "FireFromAirUnitModel");
        };
    }
    try out.put(a, &profile, "blockSelling", false);
    const attack = try @import("resolve.zig").profile(a, profile);
    const expire = try child.behavior("TowerExpireModel");
    var result = try out.node(a, .{ .attack = attack, .duration = if (expire) |v| try v.frames("lifespan") else 0 });
    if (try child.behavior("OrbitingTowerModel")) |q| {
        const x, const y = try q.value("offset").pair();
        try out.put(a, &result, "orbit", .{ .turn = q.value("rotationDegreesPerFrame"), .radius = q.value("radius"), .offset = .{ .x = x, .y = y } });
    }
    return result;
}
