//! Local compiled catalog format. No pointers, compiler padding or executable
//! content on disk. Lengths are bounded before allocating from a fresh arena.
const std = @import("std");
const graph = @import("catalog.zig");
const track = @import("../core/track.zig");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const Active = @import("../bloons/status.zig").Active;
const magic = "PCAT\x74\x00\x00\x00";
const limit = 512 * 1024 * 1024;
const heap = std.heap.page_allocator;
const header = magic.len + 8;

const Writer = struct {
    bytes: std.ArrayList(u8) = .empty,

    fn append(w: *Writer, b: []const u8) !void {
        if (b.len > limit - w.bytes.items.len) return error.ArchiveLimit;
        try w.bytes.appendSlice(heap, b);
    }
    fn put(w: *Writer, value: anytype) anyerror!void {
        const T = @TypeOf(value);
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
            .optional => {
                try w.put(value != null);
                if (value) |x| try w.put(x);
            },
            .@"struct" => |s| inline for (s.field_names) |name| try w.put(@field(value, name)),
            .array => for (value) |element| try w.put(element),
            .pointer => |p| {
                if (p.size != .slice) @compileError("Expected a slice");
                try w.put(@as(u32, @intCast(value.len)));
                if (p.child == u8) return w.append(value);
                for (value) |element| try w.put(element);
            },
            else => @compileError("Unsupported archive type " ++ @typeName(T)),
        }
    }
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
    fn array(r: *Reader, comptime T: type, n: usize) ![]T {
        if (n > r.budget / @sizeOf(T)) return error.ArchiveLimit;
        r.budget -= n * @sizeOf(T);
        return r.allocator.alloc(T, n);
    }
    fn read(r: *Reader, comptime T: type) anyerror!T {
        @setEvalBranchQuota(3000);
        var result: T = undefined;
        switch (@typeInfo(T)) {
            .void => return {},
            .@"union" => |info| {
                const tag = try r.read(info.tag_type.?);
                inline for (info.field_names, info.field_types) |name, Field| {
                    if (tag == @field(info.tag_type.?, name)) return @unionInit(T, name, try r.read(Field));
                }
                return error.InvalidCode;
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
            .optional => |o| return if (try r.read(bool)) try r.read(o.child) else null,
            .@"struct" => |s| inline for (s.field_names, s.field_types, s.field_attrs) |name, Field, attrs| {
                // PCAT 96 stored only the already capped starting pierce.
                // Other absent fields take their original default semantics.
                if (comptime (T == model.Attack and (std.mem.eql(u8, name, "max_pierce") or std.mem.eql(u8, name, "use_air_rotation"))) or
                    (T == model.Inputs and std.mem.eql(u8, name, "moab_tag")) or
                    (T == Active and std.mem.eql(u8, name, "registration")))
                {
                    @field(result, name) = if (r.version < 97) attrs.defaultValue(Field).? else try r.read(Field);
                } else if (comptime (T == model.Attack and std.mem.eql(u8, name, "check_eject")) or
                    (T == model.ExistingShot and std.mem.eql(u8, name, "last_collision_check")) or
                    (T == model.Layer and std.mem.eql(u8, name, "override_child")) or
                    (T == @import("../bloons/status.zig").Spec and std.mem.eql(u8, name, "unique")))
                {
                    @field(result, name) = if (r.version < 98) attrs.defaultValue(Field).? else try r.read(Field);
                } else if (comptime (T == @import("../bloons/status.zig").Spec and std.mem.eql(u8, name, "cascade")) or
                    (T == @import("../bloons/bloon.zig").Bloon and std.mem.eql(u8, name, "growth_origin")))
                {
                    @field(result, name) = if (r.version < 100) attrs.defaultValue(Field).? else try r.read(Field);
                } else if (comptime T == @import("../combat/flight.zig").Motion and std.mem.eql(u8, name, "emission_target")) {
                    @field(result, name) = if (r.version < 101) attrs.defaultValue(Field).? else try r.read(Field);
                } else if (comptime T == @import("../combat/flight.zig").Arrival and std.mem.eql(u8, name, "heights")) {
                    @field(result, name) = if (r.version < 103) &.{} else try r.read(Field);
                } else if (comptime (T == model.ExistingShot and std.mem.eql(u8, name, "sentry")) or
                    (T == @import("../towers/sentry.zig").Design and (std.mem.eql(u8, name, "name") or std.mem.eql(u8, name, "position_at_target") or std.mem.eql(u8, name, "height"))) or
                    (T == @import("../towers/sentry.zig").Unit and (std.mem.eql(u8, name, "next_bloon") or std.mem.eql(u8, name, "next_shot") or std.mem.eql(u8, name, "id") or std.mem.eql(u8, name, "damage") or std.mem.eql(u8, name, "pops"))))
                {
                    @field(result, name) = if (r.version < 107) attrs.defaultValue(Field).? else try r.read(Field);
                } else if (comptime (T == @import("../towers/sentry.zig").Design and std.mem.eql(u8, name, "inherit_rotation")) or
                    (T == @import("../towers/sentry.zig").Unit and std.mem.eql(u8, name, "rotation")) or
                    (T == @import("../combat/flight.zig").Motion and std.mem.eql(u8, name, "deployment_rotation")) or
                    (T == @import("../towers/trap.zig").Rules and std.mem.eql(u8, name, "full")) or
                    (T == @import("../economy/economy.zig").Pickup and std.mem.eql(u8, name, "projectile")))
                {
                    @field(result, name) = if (r.version < 111) attrs.defaultValue(Field).? else try r.read(Field);
                } else if (comptime T == model.Attack and std.mem.eql(u8, name, "aim_at_bloon")) {
                    @field(result, name) = if (r.version < 112) false else try r.read(Field);
                } else if (comptime T == model.Attack and std.mem.eql(u8, name, "instant_position")) {
                    @field(result, name) = if (r.version < 116) null else try r.read(Field);
                } else if (comptime T == model.Attack and std.mem.eql(u8, name, "projectile_fan")) {
                    @field(result, name) = if (r.version < 113) null else try r.read(Field);
                } else if (comptime T == @import("../combat/flight.zig").Motion and std.mem.eql(u8, name, "pierce_grant")) {
                    @field(result, name) = if (r.version < 114) false else try r.read(Field);
                } else if (comptime T == @FieldType(@import("../towers/sky.zig").Rule, "chill") and std.mem.eql(u8, name, "slows")) {
                    @field(result, name) = if (r.version < 115) null else try r.read(Field);
                } else if (comptime T == @import("../combat/line.zig").Line and std.mem.eql(u8, name, "tower_rotation")) {
                    @field(result, name) = if (r.version < 110) false else try r.read(Field);
                } else if (comptime T == @import("../combat/flight.zig").Motion and std.mem.eql(u8, name, "rod_ready")) {
                    @field(result, name) = if (r.version < 109) 0 else try r.read(Field);
                } else if (comptime T == @import("../towers/timing.zig").State and std.mem.eql(u8, name, "life_fraction")) {
                    @field(result, name) = if (r.version < 109) 0 else try r.read(Field);
                } else if (comptime T == @FieldType(@import("../towers/sky.zig").Rule, "rod") and std.mem.eql(u8, name, "projectile")) {
                    @field(result, name) = if (r.version < 109) model.none else try r.read(Field);
                } else if (comptime T == model.Attack and std.mem.eql(u8, name, "attack_name")) {
                    @field(result, name) = if (r.version < 108) "" else try r.read(Field);
                } else if (comptime T == model.Attack and std.mem.eql(u8, name, "post_bearing")) {
                    @field(result, name) = if (r.version < 106) null else try r.read(Field);
                } else if (comptime (T == model.Attack and (std.mem.eql(u8, name, "weapon_name") or std.mem.eql(u8, name, "projectile_name"))) or
                    (T == @import("../towers/orbit.zig").Config and std.mem.eql(u8, name, "projectile")))
                {
                    @field(result, name) = if (r.version < 105) "" else try r.read(Field);
                } else if (comptime T == model.Attack and std.mem.eql(u8, name, "orbit_display")) {
                    @field(result, name) = if (r.version < 104) null else try r.read(Field);
                } else if (comptime T == graph.Profile and std.mem.eql(u8, name, "secondary_camo")) {
                    @field(result, name) = if (r.version < 102) false else try r.read(Field);
                } else if (comptime T == model.Layer and std.mem.eql(u8, name, "collision_axis")) {
                    @field(result, name) = if (r.version < 99) model.none else try r.read(Field);
                } else @field(result, name) = try r.read(Field);
            },
            .array => |p| for (&result) |*elem| {
                elem.* = try r.read(p.child);
            },
            .pointer => |p| {
                if (p.size != .slice) @compileError("Expected a slice");
                const n = try r.read(u32);
                if (n > r.bytes.len or n > 16000000) return error.ArchiveLimit;
                const slice = try r.array(p.child, n);
                if (p.child == u8) {
                    @memcpy(slice, try r.take(n));
                } else {
                    for (slice) |*item| item.* = try r.read(p.child);
                }
                return slice;
            },
            else => @compileError("Unsupported archive type " ++ @typeName(T)),
        }
        // Earlier saves applied the bloon offset in the rail sampler.
        if (T == @import("../combat/flight.zig").Rail and r.version < 113) result.offset.y -= 4;
        if (T == model.Layer and r.version < 98) {
            // Standard layer colors from the pinned build's GrowModel.
            result.override_child = switch (result.kind) {
                .White, .Purple => .Pink,
                .Lead => .Black,
                else => null,
            };
        }
        if (T == @import("../bloons/status.zig").Spec and r.version < 98) result.unique = result.glue != 0;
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
    comptime checkPlatform();
    if (bytes.len < header or bytes.len > limit or !std.mem.startsWith(u8, bytes, "PCAT")) return error.ArchiveVersion;
    const version = std.mem.readInt(u32, bytes[4..8], .little);
    if (version < 96 or version > 116) return error.ArchiveVersion;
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
