const Text = []const u8;
const spec = @import("boss.zig");
const model = @import("../model.zig");
const std = @import("std");

pub const rounds = [_]u32{ 39, 59, 79, 99, 119 };

pub const last = rounds[rounds.len - 1] + 20;

pub const Stage = struct {
    number: u32,
    deadline: u32,
    layer: u32,
};

pub fn resolve(name: Text) !spec.Family {
    const family = std.meta.stringToEnum(spec.Family, name) orelse return error.UnknownBoss;
    return if (family.main()) family else error.UnknownBoss;
}

pub fn validate(inputs: *const model.Inputs) !void {
    const stages = inputs.boss_stages;
    if (stages.len > rounds.len) return error.InvalidBossCalendar;
    var previous: u32 = 0;
    var prior: ?*const spec.Spec = null;
    for (stages) |stage| {
        if (stage.layer >= inputs.layers.len or stage.number <= previous or stage.deadline < stage.number or stage.deadline >= stage.number +| 20) return error.InvalidBossCalendar;
        const index = inputs.layers[stage.layer].encounter;
        if (index >= inputs.encounters.len) return error.InvalidBossCalendar;
        const cfg = &inputs.encounters[index];
        if (!cfg.family().main() or cfg.tier == 0 or cfg.tier > rounds.len or rounds[cfg.tier - 1] + 1 != stage.number) return error.InvalidBossCalendar;
        if (prior) |p| if (cfg.tier != p.tier + 1 or cfg.family() != p.family() or cfg.elite != p.elite) return error.InvalidBossCalendar;
        prior = cfg;
        previous = stage.deadline;
    }
}
