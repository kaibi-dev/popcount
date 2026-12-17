const support = @import("support.zig");
const variants = @import("variants.zig");
const graph = @import("../catalog.zig");

pub const Rule = struct {
    category: u32,
    minimum: f32,
    maximum: ?f32,
    modifier: ?variants.Kind = null,
    value: f32 = 0,
    support: ?support.Config = null,
    cash: f32 = 0,
    weapon: ?graph.Weapon = null,
    carrier: ?graph.Squadron = null,
};

pub const Spec = struct {
    name: []const u8,
    delay: u32,
    count: u32,
    rules: []const Rule,
    tcboo: bool = false,
    transformation: u32 = 0,

    pub fn validate(spec: *const Spec, d: *const graph.Definition) !void {
        if (spec.count == 0 or spec.count > 4 or spec.rules.len > 1024) return error.InvalidTemple;
        for (spec.rules) |r| {
            if (r.weapon) |w| if (w.attack >= d.setup.attacks.len) return error.InvalidWeapon;
            if (r.support) |s| try s.validate(d.shop.len);
            if (r.carrier) |c| try c.validate(d);
            if (r.modifier) |k| switch (k) {
                .damage, .pierce, .rate, .range, .size, .speed, .wind => {},
                else => return error.InvalidTemple,
            };
        }
    }
};
