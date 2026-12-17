//! Tower-specific knowledge bindings. The global knowledge node selects a
//! rule. ApplyModModel on each tower controls which profiles receive it.
const Record = @import("graph.zig").Record;
const targets = @import("knowledge.zig").Selection.targets;
const out = @import("output.zig");
const Allocator = @import("std").mem.Allocator;

pub const Selection = struct {
    door: ?Record = null,
    wing: ?Record = null,

    pub fn apply(s: *Selection, m: Record) bool {
        if (m.is("DoorGunnerModModel")) {
            s.door = m;
        } else if (m.is("WingmonkeyModModel")) {
            s.wing = m;
        } else return false;
        return true;
    }

    pub fn gunner(s: *const Selection, tower: Record) !bool {
        return targets(tower, s.door);
    }

    // WingmonkeyModModel.Mutate (160a810) attaches a cloned pattern to
    // the attack that supplies the ordinary paths and updates the menu.
    pub fn pattern(s: *const Selection, a: Allocator, tower: Record, traits: *out.Node, menu: *out.Node) !void {
        if (!try targets(tower, s.wing)) return;
        const movement = try out.field(traits, "air");
        if (!movement.get("kind").is("plane")) return error.MissingFlightPaths;
        const p = try s.wing.?.require("wingmonkeyPatternModel");
        try out.put(a, movement, "wing", .{
            .speed = p.value("maxSpeed"),
            .turn = p.value("turningSpeed"),
            .trigger = p.value("minDistanceToTargetBeforeFlyover"),
            .flyover = p.value("distanceOfFlyover"),
            .bank = p.value("bankAngleMax"),
            .smoothing = p.value("bankSmoothness"),
            .delay = p.value("updateDelay"),
            .adjacent = p.value("maximumAdjacentTargetAngle"),
            .overshoot = p.value("overshootDistance"),
            .grouping = p.value("useGrouping"),
        });
        if (!try menu.hasString("Wingmonkey")) try out.add(a, menu, "Wingmonkey");
    }
};
