const graph = @import("../catalog.zig");
const std = @import("std");

pub const Spec = struct {
    level: u32,
    scale: f32,
    price: f32,
    next: u32,
    bonus: f32 = 0,
    transforms: []const f32 = &.{},
    levels: u32 = 0,
    form: ?u32 = null,
    masked: bool = false,

    pub fn validate(h: Spec, p: *const graph.Profile, d: *const graph.Definition) !void {
        if (h.level == 0 or h.level > 20 or h.scale < 0 or h.price < 0 or p.upgrades.len > 1) return error.InvalidHero;
        if (h.bonus < 0 or h.levels > 20 - h.level) return error.InvalidHero;
        for (h.transforms) |factor| if (factor < 0 or !std.math.isFinite(factor)) return error.InvalidHero;
        if (h.form) |id| {
            if (id >= d.profiles.len or d.profiles[id].shop != p.shop) return error.InvalidHeroForm;
            const other = d.profiles[id].hero orelse return error.InvalidHeroForm;
            if (other.level != h.level or other.masked == h.masked or other.form == null or
                other.form.? >= d.profiles.len or &d.profiles[other.form.?] != p) return error.InvalidHeroForm;
        }
        if (h.level == 20) {
            if (h.next != 0 or p.upgrades.len != 0) return error.InvalidHero;
        } else {
            const edge = p.offer(0) orelse return error.MissingHeroLevel;
            if (h.next == 0 or edge.next >= d.profiles.len) return error.InvalidHero;
            const later = d.profiles[edge.next].hero orelse return error.MissingHeroLevel;
            if (later.level != h.level + 1) return error.InvalidHeroLevel;
        }
    }

    pub fn cost(h: Spec, xp: f32) f32 {
        if (h.next == 0) return std.math.floatMax(f32);
        return @max(11, (@as(f32, @floatFromInt(h.next)) - xp) * h.price);
    }
};
