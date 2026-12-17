pub const Deployment = struct {
    const place = @import("placement.zig");
    const std = @import("std");

    pub const Layout = struct {
        start: f32,
        end: f32,
        spacing: f32,
        radius: f32,
        ideal: f32,
        surfaces: []const place.Surface,

        // RandomPositionModel.IsEqualAfterReferenceCheck (15c7950). Compare
        // the supported placement fields, including resolved surface rules.
        pub fn same(self: Layout, other: Layout) bool {
            if (self.start != other.start or self.end != other.end or self.spacing != other.spacing or
                self.radius != other.radius or self.ideal != other.ideal or self.surfaces.len != other.surfaces.len) return false;
            for (self.surfaces, other.surfaces) |x, y| if (!std.meta.eql(x, y)) return false;
            return true;
        }

        pub fn validate(self: Layout, areas: usize) !void {
            if (self.surfaces.len != areas or self.start < 0 or self.end <= self.start or
                self.end > 1000 or self.spacing < 0.1 or self.radius < 0) return error.InvalidDeployment;
        }
    };
};

pub const Engineer = struct {
    const child = Subtower;
    const graph = @import("../catalog.zig");

    pub const Design = struct {
        unit: child.Spec,
        explosion: u32,
    };

    pub const Sequence = struct {
        towers: []const Design,
        speed: f32,
        offset: f32,
        age: u32,

        pub fn validate(q: *const Sequence, d: *const graph.Definition) !void {
            if (q.speed <= 0 or q.age == 0 or q.towers.len == 0 or q.towers.len > 32) return error.InvalidSequence;
            for (q.towers) |*part| {
                try part.unit.validate(d);
                if (part.explosion >= d.setup.attacks.len or part.unit.landing == null) return error.InvalidSequence;
            }
        }
    };
};

pub const Carrier = struct {
    const air = @import("air.zig");
    const model = @import("../model.zig");
    name: []const u8,
    height: f32,
    count: u32,
    range: f32,
    reset: bool,
    sync_priority: bool = false,
    speed: f32,
    turn: f32,
    fighter: air.Fighter,
    mode: model.Target,
    weapons: []const @import("../catalog.zig").Weapon,

    pub fn config(c: Carrier) air.Config {
        return .{ .speed = c.speed, .turn = c.turn, .fighter = c.fighter };
    }
};

pub const Sentry = struct {
    const Vec = @import("../../core/track.zig").Vec;
    const model = @import("../model.zig");

    pub const Design = struct {
        name: []const u8 = "",
        position_at_target: bool = false,
        inherit_rotation: bool = false,
        height: f32 = 0,
        attack: u32,
        lifespan: u32,
        expiry: u32 = model.none,
    };

    pub const Kind = enum { other, Pink, Black, White, Lead, Purple, Zebra, Rainbow, Ceramic, Moab, Bfb, Zomg, Ddt, Bad };

    pub const Unit = struct {
        // The deployment projectile is unique, including after list compaction.
        id: u32 = model.none,
        next_bloon: u32 = 0,
        next_shot: u32 = 0,
        damage: u64 = 0,
        pops: u64 = 0,
        slot: u32,
        spawner: u32,
        choice: u8,
        pos: Vec,
        rotation: f32 = 0,
        height: f32,
        mode: model.Target,
        expires: u32,
        ready: u32 = 0,
        volley: u32 = 0,
        fraction: f32 = 0,
    };
};

pub const Subtower = struct {
    const Vec = @import("../../core/track.zig").Vec;
    const place = @import("placement.zig");
    const model = @import("../model.zig");
    const air = @import("air.zig");
    const graph = @import("../catalog.zig");

    pub const Landing = struct {
        radius: f32,
        spacing: f32,
        search: f32,
        blocks: bool = true,
        surfaces: []const place.Surface,

        pub fn shape(q: *const Landing) place.Shape {
            return .{ .radius = q.radius };
        }
    };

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
    };
};
