//! Local compiled catalog format. No pointers, compiler padding or executable
//! content on disk. Lengths are bounded before allocating from a fresh arena.
const std = @import("std");
const flight = @import("types/flight.zig");
const status = @import("types/status.zig");
const deployments = @import("types/deployments.zig");
const graph = @import("catalog.zig");
const track = @import("../core/track.zig");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const Active = status.Active;
const Buff = @import("types/support.zig").Buff;
// Original PCAT 117 buffs begin with a group in 0..63. An impossible
// group marks records carrying the additional native mutator fields.
const extended_buff: u8 = 0xff;
const magic = "PCAT\x75\x00\x00\x00";
const limit = 512 * 1024 * 1024;
const heap = std.heap.page_allocator;
const header = magic.len + 8;

// Frozen PCAT 96..116 wire order. Reader.read applies the original
// version gates before the sparse fields are lifted into the new slice.
const LegacyAttack = struct {
    attack_name: []const u8 = "",
    weapon_name: []const u8 = "",
    projectile_name: []const u8 = "",
    orbit_display: ?@import("types/projectiles.zig").Orbit.Config = null,
    chip_map: bool = false,
    arc_emission: bool = false,
    aim_at_bloon: bool = false,
    use_air_rotation: bool = false,
    remainder: f32 = 0,
    mana: ?u32 = null,
    sky: []const @import("types/sky.zig").Rule = &.{},
    burst_angles: []const f32 = &.{},
    fixed_range: bool = false,
    lifespan: f32 = 0,
    carry: ?model.Carry = null,
    rail_bound: bool = false,
    affliction: ?@import("types/abilities.zig").Blades.Affliction = null,
    clear_on_exit: bool = false,
    knockback_bonus: u32 = 0,
    angle: f32 = 0,
    undead: ?@import("types/necro.zig").Wave = null,
    levels: []const u32 = &.{},
    trance: ?@import("types/heroes.zig").Trance.Rule = null,
    keep_empty: bool = false,
    pause_others: u32 = 0,
    falcon: ?@import("types/companions.zig").Falcon.Rules = null,
    shark: ?@import("types/companions.zig").Shark.Rules = null,
    shark_launcher: bool = false,
    ward: ?@import("types/abilities.zig").Ward.Spec = null,
    trap: ?@import("types/weapons.zig").Trap.Rules = null,
    sentries: []const deployments.Sentry.Design = &.{},
    deployment: ?deployments.Deployment.Layout = null,
    mixture: ?@import("types/mixture.zig").Recipe = null,
    capture: ?@import("types/scrapper.zig").Capture = null,
    scrap: ?@import("types/scrapper.zig").Scrap = null,
    airborne: bool = false,
    continuous: bool = false,
    over_track: bool = false,
    delayed: ?[3]u32 = null,
    line: ?@import("types/projectiles.zig").Beam.Line = null,
    moab_damage: ?u32 = null,
    supply: ?@import("types/supply.zig").Rules = null,
    turn: f32 = 0,
    aim_height: f32 = 0,
    rate: f32 = 0,
    rules: ?@import("types/timing.zig").Rules = null,
    shared: bool = false,
    emitters: ?u64 = null,
    cold: bool = false,
    freeze_scale: f32 = 1,
    detonate: f32 = 0,
    rime: ?@import("types/weapons.zig").Frost.Rime = null,
    frost_tracking: ?@import("types/weapons.zig").Frost.Tracking = null,
    share_sight: bool = false,
    submerged: ?bool = null,
    enables: u32 = 0,
    requires: u32 = 0,
    view: f32 = 0,
    view_offset: f32 = 0,
    view_refresh: u32 = 0,
    step: f32,
    lifetime: u32,
    damage: u32,
    pierce: f32,
    max_pierce: f32 = 0,
    radius: f32,
    period: u32,
    animation: i32 = 0,
    eject: [3]f32 = .{ 0, 0, 0 },
    check_eject: bool = false,
    minimum: f32 = 0,
    reach: f32,
    global: bool = false,
    camo: bool,
    sees_camo: bool,
    immune: u32 = 0,
    pass_immune: bool = false,
    distribute: bool = true,
    through: bool = false,
    ignore_blockers: bool = false,
    collision_sight: bool = false,
    blocker: f32 = 0,
    pierce_point: bool = false,
    instant: bool = false,
    rotates: bool = true,
    count: u32 = 1,
    offset: f32 = 0,
    rotation_offset: f32 = 0,
    arc_step: f32 = 0,
    projectile_fan: ?[2]f32 = null,
    missed_rate: f32 = 0,
    cap: f32 = 0,
    ignore_multipliers: bool = false,
    modifiers: []const model.Modifier = &.{},
    filter: model.Filter = .{},
    collision: model.Filter = .{},
    force_carry: u64 = 0,
    override_distribution: bool = false,
    burst: u32 = 1,
    interval: u32 = 0,
    mount: f32 = 0,
    bearing: f32 = 0,
    post_bearing: ?f32 = null,
    markers: []const [3]f32 = &.{},
    spread_markers: bool = false,
    inherit_camo: bool = false,
    parallel: ?[3]f32 = null,
    at_target: bool = false,
    instant_position: ?model.InstantPosition = null,
    follow_target: bool = false,
    only_target: bool = false,
    collidable: bool = true,
    clear: u32 = 0,
    refresh: u32 = 0,
    persist: u32 = 0,
    absolute_age: bool = false,
    hold: u32 = 0,
    trojan: f32 = 0,
    random_rate: u32 = 0,
    triggers: []const model.Trigger = &.{},
    effects: []const u32 = &.{},
    remove: []const []const u8 = &.{},
    other: u32 = model.none,
    duplicates: ?@import("types/aircraft.zig").Jet.Duplicate = null,
    alternates: []const @import("types/timing.zig").Alternate = &.{},
    alternate: u32 = model.none,
    bonus_projectile: ?@import("types/abilities.zig").Heat.Bonus = null,
    heat_buff: ?@import("types/abilities.zig").Heat.Buff = null,
    swap_every: u32 = 0,
    paired: u32 = model.none,
    spread: ?model.Spread = null,
    random_age: ?[2]u32 = null,
    random_range: ?[3]f32 = null,
    random_angle: f32 = 0,
    rotation_cone: f32 = 0,
    random_rotation: bool = false,
    dispersion: ?f32 = null,
    seek: ?flight.Seek = null,
    arrival: ?flight.Arrival = null,
    bounce: ?flight.Bounce = null,
    first_strike: bool = false,
    focus_rate: f32 = 1,
    magus: @import("types/weapons.zig").Magus.Gate = .any,
    mana_change: i32 = 0,
    zombie: ?@import("types/weapons.zig").Magus.Zombie = null,
    curve: ?flight.Curve = null,
    acceleration: ?[4]f32 = null,
    deceleration: ?[4]f32 = null,
    curvy: ?[2]f32 = null,
    screen_edge: bool = false,
    border: ?bool = null,
    missile: ?@import("types/projectiles.zig").Missile.Spec = null,
    contact_delay: u32 = 0,
    collision_interval: u32 = 0,
    cleanses: []const @import("types/impact.zig").Cleanse = &.{},
    costs: []const @import("types/impact.zig").Cost = &.{},
    refund: ?@import("types/impact.zig").Refund = null,
    winds: []const @import("types/impact.zig").Wind = &.{},
    push: ?@import("types/impact.zig").Push = null,
    health: ?@import("types/impact.zig").Health = null,
    cash_scale: []const @import("types/impact.zig").Cash = &.{},
    inner_ring: f32 = 0,
    size_growth: ?[3]f32 = null,
    damage_growth: ?[3]f32 = null,
    tornado: bool = false,
    per_shield: f32 = 0,
    below_life: ?[2]f32 = null,
    shield_on_pop: ?[2]u32 = null,
    wrath: ?[3]f32 = null,
    primordial: ?[4]f32 = null,
    primordial_active: bool = false,
    spin: f32 = 0,
    knock_speed: f32 = 0,
    knock_exclude: u64 = 0,
    lightning: ?@import("types/projectiles.zig").Lightning.Rule = null,
    morph: u32 = model.none,
    bound: ?bool = null,
    vine: ?u32 = null,
    multi_instant: u32 = 0,
    elite: ?f32 = null,
    zero_rotation: bool = false,
    closest_marker: bool = false,
    psi: ?@import("types/heroes.zig").Psi.Spec = null,
    preference: []const u64 = &.{},
    mine_delay: u32 = 0,
    seeking_mine: bool = false,
    rebound: ?bool = null,
    fall: ?flight.Fall = null,
    pool_every: u32 = 0,
    pool: ?flight.Pool = null,
    owner_required: bool = false,

    fn lift(old: *const LegacyAttack, r: *Reader) !model.Attack {
        const Behavior = model.AttackBehavior;
        @setEvalBranchQuota(10000);
        var slots = Behavior.Builder{};
        var attack: model.Attack = undefined;
        inline for (@typeInfo(LegacyAttack).@"struct".field_names) |name| {
            if (@hasField(model.Attack, name)) {
                @field(attack, name) = @field(old, name);
            } else if (@hasField(model.EmissionFlags, name)) {
                @field(attack.flags, name) = @field(old, name);
            } else {
                @field(slots, name) = @field(old, name);
            }
        }
        const items = try r.array(Behavior, Behavior.count(&slots));
        inline for (std.enums.values(Behavior.Tag)) |tag| {
            const T = Behavior.Payload(tag);
            if (T != @FieldType(Behavior, @tagName(tag)) and @field(slots, @tagName(tag)) != null)
                try r.reserve(@sizeOf(T), 1);
        }
        try Behavior.fill(&slots, items, r.allocator);
        attack.setBehaviors(items);
        return attack;
    }
};

// The wire order is the declaration order, independently of in-memory
// offsets. Generate data for each record and share one loop per direction
// instead of emitting a fallible call sequence for every field of every type.
// Keep the decoder independent of the encoder. The simulator never
// references the writing callbacks and the compiler never references the
// reading callbacks, so the two object files only emit their own half.
const Decode = Wire(.read);
const Encode = Wire(.write);
fn Wire(comptime direction: enum { read, write }) type {
    return struct {
        const reading = direction == .read;
        const WireField = struct {
            offset: usize,
            since: u32,
            default: ?*const anyopaque,
            codec: *const Codec,
        };

        // Share the traversal of every ordinary record, slice and fixed array.
        // Typed adapters construct slices without relying on a private slice ABI.
        const Codec = struct {
            size: usize,
            kind: union(enum) {
                record: []const WireField,
                array: struct { element: *const Codec, len: usize },
                slice: struct {
                    element: *const Codec,
                    behaviors: bool,
                    access: if (reading) *const fn (*Reader, [*]u8, usize) ReadError![*]u8 else *const fn ([*]const u8) Span,
                },
                typed: if (reading) *const fn (*Reader, [*]u8) ReadError!void else *const fn (*Writer, [*]const u8) anyerror!void,
            },

            const Span = struct { ptr: [*]const u8, len: usize };

            fn of(comptime T: type) *const Codec {
                const size = @sizeOf(T);
                switch (@typeInfo(T)) {
                    .optional => |o| {
                        // Let Zig handle the optional's native representation. Its
                        // presence byte and payload codec are independent on disk.
                        const Optional = struct {
                            const payload = of(o.child);

                            fn decode(r: *Reader, dest: [*]u8) ReadError!void {
                                const out: *T = @ptrCast(@alignCast(dest));
                                if (!try r.read(bool)) {
                                    out.* = null;
                                    return;
                                }
                                var value: o.child = undefined;
                                try r.readItem(std.mem.asBytes(&value), payload);
                                out.* = value;
                            }
                            fn encode(w: *Writer, src: [*]const u8) anyerror!void {
                                const value: *const T = @ptrCast(@alignCast(src));
                                try w.put(value.* != null);
                                if (value.*) |*item| try w.writeItem(std.mem.asBytes(item), payload);
                            }
                        };
                        return &.{ .size = size, .kind = .{ .typed = if (reading) Optional.decode else Optional.encode } };
                    },
                    .@"struct" => |s| if (s.layout != .@"packed" and T != Buff and T != model.Attack and
                        T != flight.Rail and T != model.Layer and T != status.Spec)
                        return &.{ .size = size, .kind = .{ .record = wireFields(T) } },
                    .array => |a| return &.{ .size = size, .kind = .{ .array = .{ .element = of(a.child), .len = a.len } } },
                    .pointer => |p| if (p.size == .slice and p.child != u8) {
                        const Slice = struct {
                            fn view(src: [*]const u8) Span {
                                const value: *const T = @ptrCast(@alignCast(src));
                                return .{ .ptr = @ptrCast(value.ptr), .len = value.len };
                            }
                            fn allocate(r: *Reader, dest: [*]u8, n: usize) ReadError![*]u8 {
                                const out: *T = @ptrCast(@alignCast(dest));
                                const ptr = try r.allocate(@sizeOf(p.child), n, .of(p.child));
                                out.* = @as([*]p.child, @ptrCast(@alignCast(ptr)))[0..n];
                                return ptr;
                            }
                        };
                        return &.{ .size = size, .kind = .{ .slice = .{
                            .element = of(p.child),
                            .behaviors = p.child == model.AttackBehavior,
                            .access = if (reading) Slice.allocate else Slice.view,
                        } } };
                    },
                    else => {},
                }
                const Typed = struct {
                    fn decode(r: *Reader, dest: [*]u8) ReadError!void {
                        const out: *T = @ptrCast(@alignCast(dest));
                        out.* = try r.read(T);
                    }
                    fn encode(w: *Writer, src: [*]const u8) anyerror!void {
                        const value: *const T = @ptrCast(@alignCast(src));
                        try w.put(value.*);
                    }
                };
                return &.{ .size = size, .kind = .{ .typed = if (reading) Typed.decode else Typed.encode } };
            }
        };

        fn wireFields(comptime T: type) []const WireField {
            @setEvalBranchQuota(500000);
            const info = @typeInfo(T).@"struct";
            var fields: [info.field_names.len]WireField = undefined;
            var n = 0;
            for (info.field_names, info.field_types, info.field_attrs) |name, F, attrs| {
                if (T == model.Attack and std.mem.eql(u8, name, "presence")) continue;
                const since = fieldVersion(T, name);
                fields[n] = .{
                    .offset = @offsetOf(T, name),
                    .since = since,
                    .default = if (since == 96) null else attrs.default_value_ptr.?,
                    .codec = Codec.of(F),
                };
                n += 1;
            }
            const result = fields[0..n].*;
            return &result;
        }
    };
}

// Fields absent from earlier catalogs take their declared default.
fn fieldVersion(comptime T: type, comptime name: []const u8) u32 {
    if ((T == LegacyAttack and (std.mem.eql(u8, name, "max_pierce") or std.mem.eql(u8, name, "use_air_rotation"))) or
        (T == model.Inputs and std.mem.eql(u8, name, "moab_tag")) or
        (T == Active and std.mem.eql(u8, name, "registration"))) return 97;
    if ((T == LegacyAttack and std.mem.eql(u8, name, "check_eject")) or
        (T == model.ExistingShot and std.mem.eql(u8, name, "last_collision_check")) or
        (T == model.Layer and std.mem.eql(u8, name, "override_child")) or
        (T == status.Spec and std.mem.eql(u8, name, "unique"))) return 98;
    if (T == model.Layer and std.mem.eql(u8, name, "collision_axis")) return 99;
    if ((T == status.Spec and std.mem.eql(u8, name, "cascade")) or
        (T == @import("types/bloon.zig").Bloon and std.mem.eql(u8, name, "growth_origin"))) return 100;
    if (T == flight.Motion and std.mem.eql(u8, name, "emission_target")) return 101;
    if (T == graph.Profile and std.mem.eql(u8, name, "secondary_camo")) return 102;
    if (T == flight.Arrival and std.mem.eql(u8, name, "heights")) return 103;
    if (T == LegacyAttack and std.mem.eql(u8, name, "orbit_display")) return 104;
    if ((T == LegacyAttack and (std.mem.eql(u8, name, "weapon_name") or std.mem.eql(u8, name, "projectile_name"))) or
        (T == @import("types/projectiles.zig").Orbit.Config and std.mem.eql(u8, name, "projectile"))) return 105;
    if (T == LegacyAttack and std.mem.eql(u8, name, "post_bearing")) return 106;
    if ((T == model.ExistingShot and std.mem.eql(u8, name, "sentry")) or
        (T == deployments.Sentry.Design and (std.mem.eql(u8, name, "name") or std.mem.eql(u8, name, "position_at_target") or std.mem.eql(u8, name, "height"))) or
        (T == deployments.Sentry.Unit and (std.mem.eql(u8, name, "next_bloon") or std.mem.eql(u8, name, "next_shot") or std.mem.eql(u8, name, "id") or std.mem.eql(u8, name, "damage") or std.mem.eql(u8, name, "pops")))) return 107;
    if (T == LegacyAttack and std.mem.eql(u8, name, "attack_name")) return 108;
    if (T == flight.Motion and std.mem.eql(u8, name, "rod_ready")) return 109;
    if (T == @import("types/timing.zig").State and std.mem.eql(u8, name, "life_fraction")) return 109;
    if (T == @FieldType(@import("types/sky.zig").Rule, "rod") and std.mem.eql(u8, name, "projectile")) return 109;
    if (T == @import("types/projectiles.zig").Beam.Line and std.mem.eql(u8, name, "tower_rotation")) return 110;
    if ((T == deployments.Sentry.Design and std.mem.eql(u8, name, "inherit_rotation")) or
        (T == deployments.Sentry.Unit and std.mem.eql(u8, name, "rotation")) or
        (T == flight.Motion and std.mem.eql(u8, name, "deployment_rotation")) or
        (T == @import("types/weapons.zig").Trap.Rules and std.mem.eql(u8, name, "full")) or
        (T == @import("types/economy.zig").Pickup and std.mem.eql(u8, name, "projectile"))) return 111;
    if (T == LegacyAttack and std.mem.eql(u8, name, "aim_at_bloon")) return 112;
    if (T == LegacyAttack and std.mem.eql(u8, name, "projectile_fan")) return 113;
    if (T == flight.Motion and std.mem.eql(u8, name, "pierce_grant")) return 114;
    if (T == @FieldType(@import("types/sky.zig").Rule, "chill") and std.mem.eql(u8, name, "slows")) return 115;
    if (T == LegacyAttack and std.mem.eql(u8, name, "instant_position")) return 116;
    if (T == Buff and (std.mem.eql(u8, name, "priority") or std.mem.eql(u8, name, "unique") or std.mem.eql(u8, name, "mutation"))) return 117;
    return 96;
}

const Writer = struct {
    bytes: std.ArrayList(u8) = .empty,

    fn append(w: *Writer, b: []const u8) !void {
        if (b.len > limit - w.bytes.items.len) return error.ArchiveLimit;
        try w.bytes.appendSlice(heap, b);
    }
    noinline fn record(w: *Writer, src: [*]const u8, fields: []const Encode.WireField) anyerror!void {
        for (fields) |f| try w.writeItem(src + f.offset, f.codec);
    }
    fn writeItem(w: *Writer, src: [*]const u8, codec: *const Encode.Codec) anyerror!void {
        switch (codec.kind) {
            .record => |fields| try w.record(src, fields),
            .array => |a| try w.sequence(src, a.len, a.element),
            .slice => |s| {
                const span = s.access(src);
                try w.put(@as(u32, @intCast(span.len)));
                try w.sequence(span.ptr, span.len, s.element);
            },
            .typed => |t| try t(w, src),
        }
    }
    noinline fn sequence(w: *Writer, src: [*]const u8, n: usize, codec: *const Encode.Codec) anyerror!void {
        for (0..n) |i| try w.writeItem(src + i * codec.size, codec);
    }
    noinline fn put(w: *Writer, value: anytype) anyerror!void {
        const T = @TypeOf(value);
        if (T == Buff) try w.put(extended_buff);
        switch (@typeInfo(T)) {
            .void => {},
            .@"union" => switch (value) {
                inline else => |payload, tag| {
                    try w.put(tag);
                    try w.put(payload);
                },
            },
            .bool => try w.put(@as(u8, @intFromBool(value))),
            .int, .float => try w.append(std.mem.asBytes(&value)),
            .@"enum" => try w.put(std.math.cast(u32, @backingInt(value)) orelse return error.InvalidEnum),
            .optional, .array => try w.writeItem(std.mem.asBytes(&value), comptime Encode.Codec.of(T)),
            .@"struct" => |s| if (s.layout == .@"packed") {
                inline for (s.field_names) |name| try w.put(@field(value, name));
            } else try w.record(std.mem.asBytes(&value), comptime Encode.wireFields(T)),
            .pointer => |p| {
                if (p.size == .one) return w.put(value.*);
                if (p.size != .slice) @compileError("Expected a slice");
                if (p.child != u8) return w.writeItem(std.mem.asBytes(&value), comptime Encode.Codec.of(T));
                try w.put(@as(u32, @intCast(value.len)));
                try w.append(value);
            },
            else => @compileError("Unsupported archive type " ++ @typeName(T)),
        }
    }
};

const ReadError = error{
    OutOfMemory,
    TruncatedCatalog,
    ArchiveLimit,
    DuplicateAttackBehavior,
    InvalidFlag,
    InvalidNumber,
    InvalidCode,
};

const Reader = struct {
    allocator: Allocator,
    version: u32,
    budget: usize = limit,
    bytes: []const u8,

    fn take(r: *Reader, n: usize) ![]const u8 {
        if (n > r.bytes.len) return error.TruncatedCatalog;
        const result = r.bytes[0..n];
        r.bytes = r.bytes[n..];
        return result;
    }
    fn reserve(r: *Reader, size: usize, n: usize) !void {
        if (n > r.budget / size) return error.ArchiveLimit;
        r.budget -= n * size;
    }
    fn array(r: *Reader, comptime T: type, n: usize) ![]T {
        const ptr = try r.allocate(@sizeOf(T), n, .of(T));
        return @as([*]T, @ptrCast(@alignCast(ptr)))[0..n];
    }
    fn allocate(r: *Reader, size: usize, n: usize, comptime alignment: std.mem.Alignment) ![*]u8 {
        try r.reserve(size, n);
        return r.allocator.allocBytesAligned(alignment, n * size, @returnAddress());
    }
    noinline fn record(r: *Reader, dest: [*]u8, fields: []const Decode.WireField, version: u32) ReadError!void {
        for (fields) |f| {
            const ptr = dest + f.offset;
            if (version < f.since) {
                @memcpy(ptr[0..f.codec.size], @as([*]const u8, @ptrCast(f.default.?))[0..f.codec.size]);
            } else try r.readItem(ptr, f.codec);
        }
    }
    fn readItem(r: *Reader, dest: [*]u8, codec: *const Decode.Codec) ReadError!void {
        switch (codec.kind) {
            .record => |fields| try r.record(dest, fields, r.version),
            .array => |a| try r.sequence(dest, a.len, a.element),
            .slice => |s| {
                const n = try r.sliceLength(s.behaviors);
                try r.sequence(try s.access(r, dest, n), n, s.element);
            },
            .typed => |t| try t(r, dest),
        }
    }
    fn sliceLength(r: *Reader, behaviors: bool) !u32 {
        const n = try r.read(u32);
        if (n > r.bytes.len or n > 16000000) return error.ArchiveLimit;
        if (behaviors and n > @typeInfo(model.AttackBehavior).@"union".field_names.len)
            return error.DuplicateAttackBehavior;
        return n;
    }
    noinline fn sequence(r: *Reader, dest: [*]u8, n: usize, codec: *const Decode.Codec) ReadError!void {
        for (0..n) |i| try r.readItem(dest + i * codec.size, codec);
    }
    noinline fn read(r: *Reader, comptime T: type) ReadError!T {
        @setEvalBranchQuota(10000);
        if (T == model.Attack and r.version <= 116) {
            const old = try r.read(LegacyAttack);
            return old.lift(r);
        }
        var result: T = undefined;
        switch (@typeInfo(T)) {
            .void => return {},
            .@"union" => |info| {
                const tag = try r.read(info.tag_type.?);
                // read(enum) has already checked the wire code. Dispatch once,
                // even for the large AttackBehavior and power effect unions.
                return switch (tag) {
                    inline else => |field| @unionInit(T, @tagName(field), try r.read(@FieldType(T, @tagName(field)))),
                };
            },
            .bool => return switch (try r.read(u8)) {
                0 => false,
                1 => true,
                else => error.InvalidFlag,
            },
            .int, .float => {
                @memcpy(std.mem.asBytes(&result), try r.take(@sizeOf(T)));
                if (@typeInfo(T) == .float and !std.math.isFinite(result)) return error.InvalidNumber;
            },
            .@"enum" => return std.enums.fromInt(T, try r.read(u32)) orelse error.InvalidCode,
            .optional, .array => try r.readItem(std.mem.asBytes(&result), comptime Decode.Codec.of(T)),
            .@"struct" => |s| if (s.layout == .@"packed") {
                inline for (s.field_names, s.field_types) |name, Field| @field(result, name) = try r.read(Field);
            } else if (T == Buff) {
                const extended = r.version >= 117 and r.bytes.len != 0 and r.bytes[0] == extended_buff;
                if (extended) _ = try r.take(1);
                try r.record(std.mem.asBytes(&result), comptime Decode.wireFields(T), if (extended) r.version else 116);
                if (!extended) result.unique = result.stacks == 1;
            } else try r.record(std.mem.asBytes(&result), comptime Decode.wireFields(T), r.version),
            .pointer => |p| {
                if (p.size == .one) {
                    const ptr = &(try r.array(p.child, 1))[0];
                    ptr.* = try r.read(p.child);
                    return ptr;
                }
                if (p.size != .slice) @compileError("Expected a slice");
                if (p.child == u8) {
                    const n = try r.sliceLength(false);
                    const slice = try r.array(u8, n);
                    @memcpy(slice, try r.take(n));
                    return slice;
                } else try r.readItem(std.mem.asBytes(&result), comptime Decode.Codec.of(T));
            },
            else => @compileError("Unsupported archive type " ++ @typeName(T)),
        }
        if (T == model.Attack) result.setBehaviors(result.behaviors);
        // Earlier saves applied the bloon offset in the rail sampler.
        if (T == flight.Rail and r.version < 113) result.offset.y -= 4;
        if (T == model.Layer and r.version < 98) {
            // Standard layer colors from the pinned build's GrowModel.
            result.override_child = switch (result.kind) {
                .White, .Purple => .Pink,
                .Lead => .Black,
                else => null,
            };
        }
        if (T == status.Spec and r.version < 98) result.unique = result.glue != 0;
        return result;
    }
    fn pathData(r: *Reader, comptime T: type) ![]T {
        const n = try r.read(u32);
        if (n > 5000001) return error.InvalidRoute;
        const bytes = try r.take(n * @sizeOf(T));
        const result = try r.array(T, n);
        @memcpy(std.mem.sliceAsBytes(result), bytes);
        return result;
    }
};

fn checkPlatform() void {
    if (@import("builtin").cpu.arch.endian() != .little or @sizeOf(usize) != 8) @compileError("PCAT requires a little-endian 64-bit host");
}

pub fn write(data: *const graph.Definition, caches: []const track.Cache, metadata: []const u8) ![]u8 {
    comptime checkPlatform();
    var w = Writer{};
    defer w.bytes.deinit(heap);
    try w.append(magic);
    try w.put(@as(u64, 0));
    try w.put(metadata);
    try w.put(data.*);
    for (caches) |cache| {
        try w.put(cache.count);
        try w.append(std.mem.sliceAsBytes(cache.points[0..cache.count]));
        try w.put(cache.height_count);
        if (cache.heights) |z| try w.append(std.mem.sliceAsBytes(z[0..cache.height_count]));
    }
    const bytes = w.bytes.items;
    const sum = std.hash.Wyhash.hash(0, bytes[header..]);
    std.mem.writeInt(u64, bytes[magic.len..][0..8], sum, .little);
    return w.bytes.toOwnedSlice(heap);
}

pub fn open(bytes: []const u8) !*graph.Catalog {
    return openWithMetadata(bytes, null);
}

/// A recording verifier can retain the small adapter section. Other callers
/// can release the entire input buffer once the archive is decoded.
pub fn openWithMetadata(bytes: []const u8, metadata: ?*[]const u8) !*graph.Catalog {
    const root = @import("root");
    if (comptime !@hasDecl(root, "external_archive") or !root.external_archive)
        return decode(bytes, metadata);

    var catalog: *graph.Catalog = undefined;
    var ptr: [*]const u8 = undefined;
    var len: usize = undefined;
    if (popcount_open_bytes(bytes.ptr, bytes.len, &catalog, if (metadata != null) &ptr else null, &len)) |message| {
        // Error numbers are local to each Zig compilation. Reconstruct
        // the caller's error by name, including all validation failures.
        const table = comptime blk: {
            const names = std.meta.fieldNames(OpenError);
            var errors: [names.len]OpenError = undefined;
            for (names, &errors) |name, *err| err.* = @field(OpenError, name);
            break :blk errors;
        };
        const failure = std.mem.span(message);
        for (&table) |err| if (std.mem.eql(u8, @errorName(err), failure)) return err;
        unreachable;
    }
    if (metadata) |out| out.* = ptr[0..len];
    return catalog;
}

extern fn popcount_open_bytes(bytes: [*]const u8, size: usize, result: **graph.Catalog, meta: ?*[*]const u8, len: *usize) ?[*:0]const u8;

pub fn openBytes(bytes: [*]const u8, size: usize, result: **graph.Catalog, meta: ?*[*]const u8, len: *usize) callconv(.c) ?[*:0]const u8 {
    var metadata: []const u8 = undefined;
    result.* = decode(bytes[0..size], if (meta != null) &metadata else null) catch |err| return @errorName(err);
    if (meta) |out| {
        out.* = metadata.ptr;
        len.* = metadata.len;
    }
    return null;
}

const PrepareError = @typeInfo(@typeInfo(@TypeOf(graph.Catalog.prepare)).@"fn".return_type.?).error_union.error_set;
const OpenError = ReadError || PrepareError || error{ ArchiveVersion, CatalogChecksum, TrailingCatalogBytes, InvalidRoute };

fn decode(bytes: []const u8, metadata: ?*[]const u8) OpenError!*graph.Catalog {
    comptime checkPlatform();
    if (bytes.len < header or bytes.len > limit or !std.mem.startsWith(u8, bytes, "PCAT")) return error.ArchiveVersion;
    const version = std.mem.readInt(u32, bytes[4..8], .little);
    if (version < 96 or version > 117) return error.ArchiveVersion;
    const sum = std.mem.readInt(u64, bytes[magic.len..][0..8], .little);
    if (sum != std.hash.Wyhash.hash(0, bytes[header..])) return error.CatalogChecksum;
    const c = try heap.create(graph.Catalog);
    c.* = .{ .arena = .init(heap), .data = undefined, .caches = &.{} };
    errdefer c.release();
    const a = c.arena.allocator();
    var r = Reader{ .allocator = a, .bytes = bytes[header..], .version = version };
    const meta = try r.take(try r.read(u32));
    if (metadata) |ptr| ptr.* = try a.dupe(u8, meta);
    c.data = try r.read(graph.Definition);
    const caches = try r.array(track.Cache, c.data.setup.paths.len);
    c.caches = caches;
    for (caches) |*cache| {
        const xy = try r.pathData(track.Vec);
        const z = try r.pathData(f32);
        cache.* = .{ .points = xy.ptr, .heights = if (z.len == 0) null else z.ptr, .count = @intCast(xy.len), .height_count = @intCast(z.len) };
    }
    if (r.bytes.len != 0) return error.TrailingCatalogBytes;
    try c.prepare();
    return c;
}

test "legacy attacks lift sparse payloads and round trip through PCAT 117" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var writer = Writer{};
    defer writer.bytes.deinit(heap);
    const old = LegacyAttack{
        .step = 1,
        .lifetime = 30,
        .damage = 3,
        .pierce = 1,
        .radius = 2,
        .period = 5,
        .reach = 10,
        .camo = false,
        .sees_camo = true,
        .arc_emission = true,
        .use_air_rotation = true,
        .rules = .{ .minimum = 3 },
        .border = false,
        .mana = 0,
        .turn = -0.0,
        .levels = &.{ 2, 4 },
        .instant_position = .{ .fixed = true, .expire = false, .ignore_z = true },
    };
    try writer.put(old);
    var reader = Reader{ .allocator = arena.allocator(), .bytes = writer.bytes.items, .version = 116 };
    const lifted = try reader.read(model.Attack);
    try std.testing.expectEqual(0, reader.bytes.len);
    writer.bytes.clearRetainingCapacity();
    try writer.put(lifted);
    reader.bytes = writer.bytes.items;
    reader.version = 117;
    const attack = try reader.read(model.Attack);
    try std.testing.expectEqual(0, reader.bytes.len);
    try std.testing.expectEqual(old.damage, attack.damage);
    try std.testing.expectEqual(6, attack.behaviors.len);
    try std.testing.expect(attack.flags.arc_emission and !attack.flags.aim_at_bloon and attack.flags.use_air_rotation);
    try std.testing.expectEqual(3, attack.getPtr(.rules).?.minimum);
    try std.testing.expectEqual(false, attack.get(.border).?);
    try std.testing.expectEqual(0, attack.get(.mana).?);
    try std.testing.expect(std.math.signbit(attack.value(.turn)));
    try std.testing.expectEqualSlices(u32, old.levels, attack.value(.levels));
    try std.testing.expectEqual(old.instant_position, attack.get(.instant_position));
    try std.testing.expectEqual(model.none, attack.value(.alternate));
    try std.testing.expectEqual(1, attack.value(.freeze_scale));
    try std.testing.expect(!attack.has(.spread));
    try attack.validateBehaviors();
    var duplicate = attack;
    duplicate.setBehaviors(&.{ .{ .turn = 1 }, .{ .turn = 2 } });
    try std.testing.expectError(error.DuplicateAttackBehavior, duplicate.validateBehaviors());
}

test "PCAT 117 preserves unordered tags and indexes all three mask words" {
    var attack = model.Attack{ .step = 0, .lifetime = 1, .damage = 0, .pierce = 1, .radius = 0, .period = 1, .reach = 0, .camo = false, .sees_camo = false };
    const ordered = [_]model.AttackBehavior{ .{ .mana = 0 }, .{ .border = false }, .{ .display_on_emit = true } };
    const reversed = [_]model.AttackBehavior{ ordered[2], ordered[1], ordered[0] };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var writer = Writer{};
    defer writer.bytes.deinit(heap);
    for ([_][]const model.AttackBehavior{ &ordered, &reversed }) |items| {
        attack.setBehaviors(items);
        writer.bytes.clearRetainingCapacity();
        try writer.put(attack);
        var reader = Reader{ .allocator = arena.allocator(), .bytes = writer.bytes.items, .version = 117 };
        const loaded = try reader.read(model.Attack);
        try std.testing.expectEqual(0, reader.bytes.len);
        try std.testing.expectEqual(0, loaded.get(.mana).?);
        try std.testing.expectEqual(false, loaded.get(.border).?);
        try std.testing.expect(loaded.value(.display_on_emit));
        try std.testing.expect(!loaded.has(.carrier));
        try std.testing.expectEqual(std.meta.activeTag(items[0]), std.meta.activeTag(loaded.behaviors[0]));
    }
}

test "support records preserve priority and uniqueness and accept pre-extension PCAT 96 through 117" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var writer = Writer{};
    defer writer.bytes.deinit(heap);
    const buff = Buff{ .group = 3, .kind = .rate, .value = 0.85, .own = false, .everywhere = true, .priority = -7, .unique = false, .stacks = 1, .mutation = .debuff };
    // Write the original declaration order, without the extension marker.
    for (comptime Encode.wireFields(Buff)) |field| {
        if (field.since == 96) try writer.writeItem(@as([*]const u8, std.mem.asBytes(&buff)) + field.offset, field.codec);
    }
    for (96..118) |version| {
        var reader = Reader{ .allocator = arena.allocator(), .bytes = writer.bytes.items, .version = @intCast(version) };
        const old = try reader.read(Buff);
        try std.testing.expectEqual(0, reader.bytes.len);
        try std.testing.expect(old.unique and old.priority == 0 and old.mutation == .ordinary);
        try std.testing.expectEqual(buff.value, old.value);
    }
    writer.bytes.clearRetainingCapacity();
    try writer.put(buff);
    var reader = Reader{ .allocator = arena.allocator(), .bytes = writer.bytes.items, .version = 117 };
    try std.testing.expectEqualDeep(buff, try reader.read(Buff));
    try std.testing.expectEqual(0, reader.bytes.len);
}
