const none = @import("../model.zig").none;
const maps = @import("maps.zig");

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
};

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

    pub fn validate(q: Step, spec: *const maps.Spec, lanes: usize) !void {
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
