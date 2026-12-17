//! Immutable attack extensions. Tag ordinals are part of PCAT starting in
//! version 117. Append new variants at the end to keep existing tags stable.
const std = @import("std");
const projectiles = @import("projectiles.zig");
const weapons = @import("weapons.zig");
const deployments = @import("deployments.zig");
const abilities = @import("abilities.zig");
const companions = @import("companions.zig");
const timing = @import("timing.zig");
const sky = @import("sky.zig");
const scrapper = @import("scrapper.zig");
const flight = @import("flight.zig");
const impact = @import("impact.zig");
const supply = @import("supply.zig");

pub const Spread = struct {
    plain: bool = false,
    arc: bool,
    angle: f32,
    start: f32,
    jitter: ?f32,
    offset: f32,
    eject: f32,
    speed: ?[2]f32,
};
pub const Carry = struct {
    targets: u64,
    colliders: u64,
    damage: u32,
    step: f32,
    reverse: bool,
};

pub const InstantPosition = struct { fixed: bool, expire: bool, ignore_z: bool };

pub const AttackBehavior = union(enum) {
    orbit_display: projectiles.Orbit.Config,
    chip_map: bool,
    mana: u32,
    sky: []const sky.Rule,
    burst_angles: []const f32,
    carry: Carry,
    rail_bound: bool,
    affliction: abilities.Blades.Affliction,
    clear_on_exit: bool,
    knockback_bonus: u32,
    undead: @import("necro.zig").Wave,
    levels: []const u32,
    trance: @import("heroes.zig").Trance.Rule,
    keep_empty: bool,
    pause_others: u32,
    falcon: *const companions.Falcon.Rules,
    shark: *const companions.Shark.Rules,
    shark_launcher: bool,
    ward: abilities.Ward.Spec,
    trap: *const weapons.Trap.Rules,
    sentries: []const deployments.Sentry.Design,
    deployment: deployments.Deployment.Layout,
    mixture: *const @import("mixture.zig").Recipe,
    capture: scrapper.Capture,
    scrap: scrapper.Scrap,
    over_track: bool,
    delayed: [3]u32,
    line: projectiles.Beam.Line,
    moab_damage: u32,
    supply: supply.Rules,
    turn: f32,
    rules: *const timing.Rules,
    emitters: u64,
    cold: bool,
    freeze_scale: f32,
    detonate: f32,
    rime: weapons.Frost.Rime,
    frost_tracking: weapons.Frost.Tracking,
    submerged: bool,
    enables: u32,
    requires: u32,
    view: f32,
    view_offset: f32,
    view_refresh: u32,
    projectile_fan: [2]f32,
    force_carry: u64,
    post_bearing: f32,
    markers: []const [3]f32,
    spread_markers: bool,
    parallel: [3]f32,
    instant_position: InstantPosition,
    hold: u32,
    trojan: f32,
    random_rate: u32,
    other: u32,
    duplicates: @import("aircraft.zig").Jet.Duplicate,
    alternates: []const timing.Alternate,
    alternate: u32,
    bonus_projectile: abilities.Heat.Bonus,
    heat_buff: abilities.Heat.Buff,
    swap_every: u32,
    paired: u32,
    spread: Spread,
    random_age: [2]u32,
    random_range: [3]f32,
    random_angle: f32,
    rotation_cone: f32,
    random_rotation: bool,
    dispersion: f32,
    seek: flight.Seek,
    arrival: flight.Arrival,
    bounce: flight.Bounce,
    first_strike: bool,
    focus_rate: f32,
    magus: weapons.Magus.Gate,
    mana_change: i32,
    zombie: weapons.Magus.Zombie,
    curve: *const flight.Curve,
    acceleration: [4]f32,
    deceleration: [4]f32,
    curvy: [2]f32,
    screen_edge: bool,
    border: bool,
    missile: projectiles.Missile.Spec,
    cleanses: []const impact.Cleanse,
    costs: []const impact.Cost,
    refund: impact.Refund,
    winds: []const impact.Wind,
    push: impact.Push,
    health: impact.Health,
    cash_scale: []const impact.Cash,
    inner_ring: f32,
    size_growth: [3]f32,
    damage_growth: [3]f32,
    tornado: bool,
    per_shield: f32,
    below_life: [2]f32,
    shield_on_pop: [2]u32,
    wrath: [3]f32,
    primordial: [4]f32,
    primordial_active: bool,
    spin: f32,
    knock_speed: f32,
    knock_exclude: u64,
    lightning: projectiles.Lightning.Rule,
    morph: u32,
    bound: bool,
    vine: u32,
    multi_instant: u32,
    elite: f32,
    zero_rotation: bool,
    closest_marker: bool,
    psi: @import("heroes.zig").Psi.Spec,
    preference: []const u64,
    mine_delay: u32,
    seeking_mine: bool,
    rebound: bool,
    fall: flight.Fall,
    pool_every: u32,
    pool: flight.Pool,
    aim_height: f32,
    share_sight: bool,
    rotate_air_unit: struct { center: bool },
    attack_origin: struct { offset: [2]f32, independent: bool, eject: bool },
    use_main_rotation: bool,
    rotate_during_throw: bool,
    scrap_collection: struct { spread: ?f32, layers: []const u32 },
    carrier: *const deployments.Carrier,
    display_on_emit: bool,
    expire_on_boss_spawn: bool,
    cant_be_reflected: bool,
    power_projectile: bool,

    pub const Tag = std.meta.Tag(AttackBehavior);

    // Large, infrequent payloads live in the same arena as the immutable
    // slice. Builders and callers continue to work with the payload type.
    pub fn Payload(comptime tag: Tag) type {
        const T = @FieldType(AttackBehavior, @tagName(tag));
        return if (@typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) @typeInfo(T).pointer.child else T;
    }

    pub inline fn payloadPtr(item: *const AttackBehavior, comptime tag: Tag) *const Payload(tag) {
        const field = &@field(item, @tagName(tag));
        return if (@FieldType(AttackBehavior, @tagName(tag)) == Payload(tag)) field else field.*;
    }

    /// Optional behaviors preserve explicit zero/false payloads. For fields
    /// with an identity value the builder omits only that value.
    pub fn default(comptime tag: Tag) ?Payload(tag) {
        return switch (tag) {
            .chip_map, .rail_bound, .clear_on_exit, .keep_empty, .shark_launcher, .over_track, .cold, .spread_markers, .random_rotation, .first_strike, .screen_edge, .tornado, .primordial_active, .zero_rotation, .closest_marker, .seeking_mine, .share_sight, .use_main_rotation, .rotate_during_throw, .display_on_emit, .expire_on_boss_spawn, .cant_be_reflected, .power_projectile => false,
            .knockback_bonus, .pause_others, .turn, .detonate, .enables, .requires, .view, .view_offset, .view_refresh, .force_carry, .hold, .trojan, .random_rate, .swap_every, .random_angle, .rotation_cone, .mana_change, .inner_ring, .per_shield, .spin, .knock_speed, .knock_exclude, .multi_instant, .mine_delay, .pool_every, .aim_height => 0,
            .freeze_scale, .focus_rate => 1,
            .other, .alternate, .paired, .morph => std.math.maxInt(u32),
            .magus => .any,
            .sky, .burst_angles, .levels, .sentries, .markers, .alternates, .cleanses, .costs, .winds, .cash_scale, .preference => &.{},
            else => null,
        };
    }

    /// Temporary, typed edit slots for JSON assignment and derived attacks.
    /// Only the packed, non-default entries survive in the catalog or bank.
    pub const Builder = blk: {
        @setEvalBranchQuota(10000);
        const info = @typeInfo(AttackBehavior).@"union";
        var types: [info.field_names.len]type = undefined;
        var attrs: [types.len]std.lang.Type.Struct.FieldAttributes = undefined;
        for (info.field_names, 0..) |name, i| {
            const T = Payload(@field(Tag, name));
            const initial = default(@field(Tag, name));
            types[i] = if (initial != null) T else ?T;
            const value: types[i] = initial orelse null;
            attrs[i] = .{ .default_value_ptr = @ptrCast(&value) };
        }
        break :blk @Struct(.auto, null, info.field_names, &types, &attrs);
    };

    pub fn edit(items: []const AttackBehavior) Builder {
        var result = Builder{};
        for (items) |*item| switch (item.*) {
            inline else => |_, tag| @field(result, @tagName(tag)) = item.payloadPtr(tag).*,
        };
        return result;
    }

    fn active(b: *const Builder, comptime tag: Tag) bool {
        const v = @field(b, @tagName(tag));
        if (comptime default(tag)) |initial| {
            if (@typeInfo(@TypeOf(v)) == .pointer) return v.len != 0;
            if (@TypeOf(v) == f32) return @as(u32, @bitCast(v)) != @as(u32, @bitCast(initial));
            return v != initial;
        }
        return v != null;
    }

    pub fn count(b: *const Builder) usize {
        @setEvalBranchQuota(10000);
        var n: usize = 0;
        inline for (std.enums.values(Tag)) |tag| n += @intFromBool(active(b, tag));
        return n;
    }

    pub fn fill(b: *const Builder, items: []AttackBehavior, allocator: std.mem.Allocator) !void {
        @setEvalBranchQuota(10000);
        var i: usize = 0;
        inline for (std.enums.values(Tag)) |tag| {
            if (active(b, tag)) {
                const v = @field(b, @tagName(tag));
                const payload = if (comptime default(tag) == null) v.? else v;
                const T = Payload(tag);
                const stored = if (T == @FieldType(AttackBehavior, @tagName(tag))) payload else blk: {
                    const ptr = try allocator.create(T);
                    ptr.* = payload;
                    break :blk ptr;
                };
                items[i] = @unionInit(AttackBehavior, @tagName(tag), stored);
                i += 1;
            }
        }
        std.debug.assert(i == items.len);
    }

    pub fn build(b: *const Builder, allocator: std.mem.Allocator) ![]const AttackBehavior {
        const items = try allocator.alloc(AttackBehavior, count(b));
        try fill(b, items, allocator);
        return items;
    }
};
