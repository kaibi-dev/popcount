const model = @import("../model.zig");
const advance = @import("sky.zig").advance;
const none = model.none;
const std = @import("std");

pub const Rule = union(enum) {
    wind: struct { duration: u32, low: f32, high: f32, interval: u32, speed: f32, moab: bool, arrow: u32, vacuum: u32 },
    chill: struct { duration: u32, slow: u32, multiplier: f32, radius_multiplier: f32, radius: f32, moab: bool, first: f32, second: f32, reach: f32, count: u32, cost: f32, shard: u32, slows: ?[4]u32 = null },
    charge: struct { duration: u32, radius: f32, turn: f32, angle: f32, cooldown: u32, stun: u32, damage: u32, bolt: u32, magnet: []const []const u8, types: []const []const u8 },
    rod: struct { projectile: u32 = none, cooldown: u32, spacing: f32, radius: f32, base: f32, scale: bool, interval: u32, lifespan: u32, bolt: u32 },
    override: struct { tags: u64, extra: f32 },
    remains: struct { tags: u64, states: []const []const u8, popped: bool, patch: u32 },
    explode: struct { fraction: f32, explosion: u32 },

    pub fn validate(r: Rule, n: usize) !void {
        const valid = switch (r) {
            .wind => |q| q.arrow < n and q.vacuum < n and q.interval > 0,
            .charge => |q| q.bolt < n and q.cooldown > 0,
            .chill => |q| q.shard < n and q.count < 1024,
            .rod => |q| (q.projectile == none or q.projectile < n) and q.bolt < n and q.base > 0 and q.interval > 0,
            .remains => |q| q.patch < n,
            .explode => |q| q.explosion < n,
            else => true,
        };
        if (!valid) return error.InvalidSkyProjectile;
    }
};

pub const Config = struct {
    long: ?u32 = null,
    pierce: ?struct { states: []const []const u8, duration: u32, factor: f32, add: f32, cap: f32 } = null,
    range: ?struct { base: f32, step: f32, damage: f32, cap: f32 } = null,
    winter: ?struct { damage: f32, count: f32, cap: f32, duration: u32 } = null,
    camo: bool = false,
    focus: ?struct { range: f32, rate: f32, lifetime: f32 } = null,
    rods: bool = false,
};

pub const Stage = struct {
    until: u32 = 0,
    level: u8 = 0,

    pub fn advance(self: *Stage, clock: u32, duration: u32) u8 {
        const old = if (self.until > clock) self.level else 0;
        self.level = @min(old + 1, 3);
        self.until = clock +| duration;
        return old;
    }
};

pub const Ailments = struct {
    wind: Stage = .{},
    chill: Stage = .{},
    charge: Stage = .{},
    charged_by: u32 = none,
    cooldown: u32 = 0,
    stunned: u32 = 0,
    slow_until: u32 = 0,
    slow: f32 = 1,
    gust: u32 = none,
    repeat: u32 = 0,

    pub fn scale(self: *const Ailments, clock: u32) f32 {
        if (self.stunned > clock) return 0;
        return if (self.slow_until > clock) self.slow else 1;
    }

    pub fn has(self: *const Ailments, clock: u32, name: []const u8) bool {
        if (std.mem.eql(u8, name, "Chilled")) return self.chill.until > clock;
        if (std.mem.eql(u8, name, "Galvanized")) return self.charge.until > clock;
        if (std.mem.eql(u8, name, "SkywardenLash")) return self.wind.until > clock;
        if (std.mem.eql(u8, name, "Stun")) return self.stunned > clock;
        return false;
    }
};

pub const Zap = struct { duration: u32, interval: u32, delay: u32, attack: u32 };
