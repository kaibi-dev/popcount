//! Disposable, machine-local observer cache. Only little-endian hosts write
//! PEVD. Bump magic whenever the event schema or parsing semantics change.
//! Header, event stream, then length-prefixed strings. The checksum covers
//! the stream, strings and header (excluding the checksum itself). As with
//! compiler caches the directory is trusted; use gate --no-cache to audit
//! the original bytes independently of file metadata and cache contents.
const std = @import("std");
const json = @import("evidence_json.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Text = []const u8;
const Sha = std.crypto.hash.sha2.Sha256;
const Digest = [32]u8;
// Wyhash detects corruption of the entire trusted local cache. Source
// identity and the independent report binding still use SHA-256.
const Checksum = std.hash.Wyhash;
const magic = "PEVD0002".*;

const Source = extern struct {
    path_key: Digest,
    size: u64,
    inode: u64,
    mtime: [16]u8,
    ctime: [16]u8,

    fn read(io: Io, file: Io.File, key: Digest) !Source {
        const stat = try file.stat(io);
        return .{
            .path_key = key,
            .size = stat.size,
            .inode = @bitCast(stat.inode),
            .mtime = @bitCast(@as(i128, stat.mtime.nanoseconds)),
            .ctime = @bitCast(@as(i128, stat.ctime.nanoseconds)),
        };
    }
};

const Header = extern struct {
    version: [8]u8 = magic,
    source: Source,
    source_sha256: Digest,
    events_size: u64,
    checksum: u64 = undefined,

    fn digest(h: *const Header, hash: *Checksum) u64 {
        hash.update(std.mem.asBytes(h)[0..@offsetOf(Header, "checksum")]);
        return hash.final();
    }

    fn matches(h: *const Header, source: Source, expected: ?Text) bool {
        if (!std.mem.eql(u8, &h.version, &magic) or !std.meta.eql(h.source, source)) return false;
        if (expected) |hex| if (!std.mem.eql(u8, hex, &std.fmt.bytesToHex(h.source_sha256, .lower))) return false;
        return true;
    }
};

// The high bits of the name index distinguish missing id/z from zero.
// Keep numeric values in their original types. No implicit struct padding.
const has_id: u32 = 1 << 31;
const has_z: u32 = 1 << 30;
const index_mask = has_z - 1;
const Bloon = extern struct { hp: i64, id: u32, name: u32, path: u32, x: f32, y: f32, z: f32, distance: f32, leak: f32 };
const Shot = extern struct { id: u32, name: u32, tower: u32, pierce: f32, x: f32, y: f32, z: f32 };
const Child = extern struct { id: u32, parent: u32, model: u32, x: f32, y: f32, damage: [8]u8, pops: [8]u8 };
const fields = .{ "frame", "cash", "lives", "shield", "syncedNext", "parent", "tower", "name", "RateFrames", "animationOffsetFrames", "lastEmission", "animationStartedAt", "children", "bloons", "shots" };
comptime {
    std.debug.assert(@sizeOf(Bloon) == 40 and @sizeOf(Shot) == 28 and @sizeOf(Child) == 36);
    std.debug.assert(@typeInfo(json.Event).@"struct".field_names.len == fields.len + 3);
}

// Actor order is usually stable except for removals. A literal encodes
// any row, including new actors, reordered actors and metadata changes.
// Otherwise the low six bits skip rows in the previous array. The upper
// two bits select 0, 1, 2 or 4 bytes per motion component. Predict the next
// IEEE bit pattern with wrapping integer differences. No float arithmetic,
// quantization or dependence on the simulator is involved.
fn Actors(comptime T: type) type {
    return struct {
        const Self = @This();
        const axes = if (T == Bloon) .{ "x", "y", "distance" } else .{ "x", "y" };
        const Motion = @Vector(axes.len, i32);
        const State = struct { row: T, delta: Motion = @splat(0) };
        const literal = 0xff;
        previous: std.ArrayList(State) = .empty,
        current: std.ArrayList(State) = .empty,
        index: usize = 0,

        fn begin(self: *Self, a: Allocator, count: usize) !void {
            std.mem.swap(std.ArrayList(State), &self.previous, &self.current);
            self.current.clearRetainingCapacity();
            try self.current.ensureTotalCapacity(a, count);
            self.index = 0;
        }

        fn position(row: T) Motion {
            var v: Motion = undefined;
            inline for (axes, 0..) |axis, i| v[i] = @bitCast(@field(row, axis));
            return v;
        }

        fn encode(self: *Self, e: *Encoder, row: T) !void {
            const remaining = self.previous.items[self.index..];
            for (remaining[0..@min(remaining.len, 63)], 0..) |*old, skip| {
                if (old.row.id != row.id) continue;
                var fixed = row;
                inline for (axes) |axis| @field(fixed, axis) = @field(old.row, axis);
                if (!std.mem.eql(u8, std.mem.asBytes(&fixed), std.mem.asBytes(&old.row))) break;
                const delta = position(row) -% position(old.row);
                const diff = delta -% old.delta;
                self.index += skip + 1;
                self.current.appendAssumeCapacity(.{ .row = row, .delta = delta });
                const n: u8 = @intCast(skip);
                if (@reduce(.And, diff == @as(Motion, @splat(0)))) return e.put(n);
                inline for (.{ i8, i16, i32 }, 1..) |I, code| {
                    const small: @Vector(axes.len, I) = @truncate(diff);
                    if (@reduce(.And, diff == @as(Motion, small))) {
                        try e.put(n | @as(u8, code << 6));
                        return e.put(@as([axes.len]I, small));
                    }
                }
                unreachable;
            }
            self.current.appendAssumeCapacity(.{ .row = row });
            try e.put(@as(u8, literal));
            try e.put(row);
        }

        fn decode(self: *Self, c: *Cursor) !T {
            const tag = try c.read(u8);
            if (tag == literal) {
                const row = try c.read(T);
                self.current.appendAssumeCapacity(.{ .row = row });
                return row;
            }
            self.index += tag & 63;
            if (self.index >= self.previous.items.len) return error.InvalidEvidenceCache;
            var state = self.previous.items[self.index];
            self.index += 1;
            const diff: Motion = switch (tag >> 6) {
                0 => @splat(0),
                1 => @as(@Vector(axes.len, i8), try c.read([axes.len]i8)),
                2 => @as(@Vector(axes.len, i16), try c.read([axes.len]i16)),
                else => try c.read([axes.len]i32),
            };
            state.delta +%= diff;
            const pos = position(state.row) +% state.delta;
            inline for (axes, 0..) |axis, i| @field(state.row, axis) = @bitCast(pos[i]);
            self.current.appendAssumeCapacity(state);
            return state.row;
        }
    };
}

const Encoder = struct {
    a: Allocator,
    buf: std.ArrayList(u8) = .empty,
    table: std.StringArrayHashMapUnmanaged(void) = .empty,
    bloons: Actors(Bloon) = .{},
    shots: Actors(Shot) = .{},

    fn put(e: *Encoder, v: anytype) !void {
        try e.buf.appendSlice(e.a, std.mem.asBytes(&v));
    }

    fn intern(e: *Encoder, text: Text) !u32 {
        const slot = try e.table.getOrPut(e.a, text);
        if (!slot.found_existing) slot.key_ptr.* = try e.a.dupe(u8, text);
        if (slot.index > index_mask) return error.TableTooLarge;
        return @intCast(slot.index);
    }

    fn actorName(e: *Encoder, row: anytype) !u32 {
        var index = try e.intern(row.name);
        if (row.id != null) index |= has_id;
        if (row.z != null) index |= has_z;
        return index;
    }

    fn append(e: *Encoder, event: json.Event) !void {
        var mask: u32 = @backingInt(event.kind);
        inline for (fields, 0..) |key, i| {
            if (@field(event, key) != null) mask |= 1 << (i + 8);
        }
        try e.put(mask);
        try e.put(event.round);
        try e.put(event.tick);
        inline for (fields) |key| {
            if (@field(event, key)) |v| {
                if (@TypeOf(v) == Text) {
                    try e.put(try e.intern(v));
                } else if (comptime std.mem.eql(u8, key, "children")) {
                    try e.put(@as(u32, @intCast(v.len)));
                    for (v) |q| try e.put(Child{ .id = q.id, .parent = q.parent, .model = try e.intern(q.model), .x = q.x, .y = q.y, .damage = @bitCast(q.damageDealt), .pops = @bitCast(q.pops) });
                } else if (comptime std.mem.eql(u8, key, "bloons")) {
                    try e.put(@as(u32, @intCast(v.items.len)));
                    try e.bloons.begin(e.a, v.items.len);
                    for (v.items) |q| {
                        const wire = Bloon{ .id = q.id orelse 0, .name = try e.actorName(q), .path = try e.intern(q.path), .hp = q.hp, .x = q.x, .y = q.y, .z = q.z orelse 0, .distance = q.distance, .leak = q.leak };
                        try e.bloons.encode(e, wire);
                    }
                } else if (comptime std.mem.eql(u8, key, "shots")) {
                    try e.put(@as(u32, @intCast(v.items.len)));
                    try e.shots.begin(e.a, v.items.len);
                    for (v.items) |q| {
                        const wire = Shot{ .id = q.id orelse 0, .name = try e.actorName(q), .tower = q.tower, .pierce = q.pierce, .x = q.x, .y = q.y, .z = q.z orelse 0 };
                        try e.shots.encode(e, wire);
                    }
                } else try e.put(v);
            }
        }
    }

    fn writeTable(e: *Encoder) !void {
        for (e.table.keys()) |key| {
            try e.put(@as(u32, @intCast(key.len)));
            try e.buf.appendSlice(e.a, key);
        }
    }
};

const Cursor = struct {
    rest: Text,

    fn take(c: *Cursor, n: usize) !Text {
        if (n > c.rest.len) return error.InvalidEvidenceCache;
        const bytes = c.rest[0..n];
        c.rest = c.rest[n..];
        return bytes;
    }

    fn read(c: *Cursor, comptime T: type) !T {
        return std.mem.bytesToValue(T, try c.take(@sizeOf(T)));
    }

    fn rows(c: *Cursor, comptime T: type) ![]align(1) const T {
        const count = try c.read(u32);
        if (count > c.rest.len / @sizeOf(T)) return error.InvalidEvidenceCache;
        return std.mem.bytesAsSlice(T, try c.take(count * @as(usize, @sizeOf(T))));
    }
};

// The verifier borrows the motion predictor's output until the next
// event. Only the codec round-trip tests need expanded JSON actors.
pub const Frame = struct {
    bloons: ?[]const Actors(Bloon).State = null,
    shots: ?[]const Actors(Shot).State = null,
    name: ?u32 = null,
};

pub fn actor(state: anytype) switch (@TypeOf(state.row)) {
    Bloon => struct { id: ?u32, name: u32, path: u32, hp: i64, x: f32, y: f32, z: ?f32, distance: f32, leak: f32 },
    Shot => struct { id: ?u32, name: u32, tower: u32, pierce: f32, x: f32, y: f32, z: ?f32 },
    else => unreachable,
} {
    const q = state.row;
    const id = if (q.name & has_id != 0) q.id else null;
    const z = if (q.name & has_z != 0) q.z else null;
    const name = q.name & index_mask;
    if (@TypeOf(q) == Bloon) return .{ .id = id, .name = name, .path = q.path, .hp = q.hp, .x = q.x, .y = q.y, .z = z, .distance = q.distance, .leak = q.leak };
    return .{ .id = id, .name = name, .tower = q.tower, .pierce = q.pierce, .x = q.x, .y = q.y, .z = z };
}

const Decoder = struct {
    arena: Allocator,
    bloons: Actors(Bloon) = .{},
    shots: Actors(Shot) = .{},
    data: Cursor,
    strings: []const Text,

    fn init(a: Allocator, body: Text, size: u64) !Decoder {
        if (size > body.len) return error.InvalidEvidenceCache;
        const n: usize = @intCast(size);
        var table = Cursor{ .rest = body[n..] };
        var strings: std.ArrayList(Text) = .empty;
        while (table.rest.len != 0) {
            const len = try table.read(u32);
            try strings.append(a, try table.take(len));
        }
        return .{ .arena = a, .data = .{ .rest = body[0..n] }, .strings = strings.items };
    }

    fn string(d: *const Decoder, index: u32) !Text {
        if (index >= d.strings.len) return error.InvalidEvidenceCache;
        return d.strings[index];
    }

    fn next(d: *Decoder, a: Allocator, frame: ?*Frame) !?json.Event {
        if (frame) |f| f.* = .{};
        const c = &d.data;
        if (c.rest.len == 0) return null;
        const mask = try c.read(u32);
        const kinds = std.enums.values(json.Kind);
        if (mask & 255 >= kinds.len or mask >> (fields.len + 8) != 0) return error.InvalidEvidenceCache;
        var event = json.Event{ .kind = kinds[mask & 255], .round = try c.read(u32), .tick = try c.read(u32) };
        inline for (fields, 0..) |key, i| {
            if (mask & (1 << (i + 8)) != 0) {
                const T = @typeInfo(@TypeOf(@field(event, key))).optional.child;
                if (T == Text) {
                    const index = try c.read(u32);
                    @field(event, key) = try d.string(index);
                    if (frame) |f| f.name = index;
                } else if (comptime std.mem.eql(u8, key, "children")) {
                    const rows = try c.rows(Child);
                    const out = try a.alloc(json.Child, rows.len);
                    for (rows, out) |q, *child| child.* = .{ .id = q.id, .parent = q.parent, .model = try d.string(q.model), .x = q.x, .y = q.y, .damageDealt = @bitCast(q.damage), .pops = @bitCast(q.pops) };
                    event.children = out;
                } else if (comptime std.mem.eql(u8, key, "bloons")) {
                    const count = try c.read(u32);
                    if (count > c.rest.len) return error.InvalidEvidenceCache;
                    try d.bloons.begin(d.arena, count);
                    if (frame) |f| {
                        for (0..count) |_| {
                            const q = try d.bloons.decode(c);
                            if ((q.name & index_mask) >= d.strings.len or q.path >= d.strings.len) return error.InvalidEvidenceCache;
                        }
                        f.bloons = d.bloons.current.items;
                    } else {
                        const out = try a.alloc(json.RecordedBloon, count);
                        for (out) |*b| {
                            const q = try d.bloons.decode(c);
                            b.* = .{ .id = if (q.name & has_id != 0) q.id else null, .name = try d.string(q.name & index_mask), .hp = q.hp, .x = q.x, .y = q.y, .z = if (q.name & has_z != 0) q.z else null, .distance = q.distance, .path = try d.string(q.path), .leak = q.leak };
                        }
                        event.bloons = .{ .items = out };
                    }
                } else if (comptime std.mem.eql(u8, key, "shots")) {
                    const count = try c.read(u32);
                    if (count > c.rest.len) return error.InvalidEvidenceCache;
                    try d.shots.begin(d.arena, count);
                    if (frame) |f| {
                        for (0..count) |_| {
                            const q = try d.shots.decode(c);
                            if ((q.name & index_mask) >= d.strings.len) return error.InvalidEvidenceCache;
                        }
                        f.shots = d.shots.current.items;
                    } else {
                        const out = try a.alloc(json.RecordedShot, count);
                        for (out) |*p| {
                            const q = try d.shots.decode(c);
                            p.* = .{ .id = if (q.name & has_id != 0) q.id else null, .name = try d.string(q.name & index_mask), .tower = q.tower, .pierce = q.pierce, .x = q.x, .y = q.y, .z = if (q.name & has_z != 0) q.z else null };
                        }
                        event.shots = .{ .items = out };
                    }
                } else @field(event, key) = try c.read(T);
            }
        }
        return event;
    }
};

const Hit = struct {
    file: Io.File,
    map: Io.File.MemoryMap,
    decoder: Decoder,

    fn open(a: Allocator, io: Io, path: Text, source: Source, expected: ?Text) !Hit {
        const file = try Io.Dir.cwd().openFile(io, path, .{});
        errdefer file.close(io);
        const len = try file.length(io);
        if (len < @sizeOf(Header) or len > std.math.maxInt(usize)) return error.InvalidEvidenceCache;
        var map = try Io.File.MemoryMap.create(io, file, .{ .len = @intCast(len), .protection = .{ .read = true, .write = false }, .populate = false });
        errdefer map.destroy(io);
        const header = std.mem.bytesToValue(Header, map.memory[0..@sizeOf(Header)]);
        if (!header.matches(source, expected)) return error.StaleEvidence;
        const body = map.memory[@sizeOf(Header)..];
        var hash = Checksum.init(0);
        hash.update(body);
        if (header.checksum != header.digest(&hash)) return error.InvalidEvidenceCache;
        return .{ .file = file, .map = map, .decoder = try Decoder.init(a, body, header.events_size) };
    }
};

const Build = struct {
    file: Io.File.Atomic,
    encoder: Encoder,
    offset: u64 = 0,
    hash: Checksum = .init(0),

    fn flush(b: *Build, io: Io) !void {
        const data = b.encoder.buf.items;
        try b.file.file.writePositionalAll(io, data, @sizeOf(Header) + b.offset);
        b.hash.update(data);
        b.offset += data.len;
        b.encoder.buf.clearRetainingCapacity();
    }

    fn append(b: *Build, io: Io, event: json.Event) !void {
        try b.encoder.append(event);
        if (b.encoder.buf.items.len >= 1024 * 1024) try b.flush(io);
    }

    fn publish(b: *Build, io: Io, source: Source, digest: Digest) !void {
        var header = Header{ .source = source, .source_sha256 = digest, .events_size = b.offset + b.encoder.buf.items.len };
        try b.encoder.writeTable();
        try b.flush(io);
        header.checksum = header.digest(&b.hash);
        try b.file.file.writePositionalAll(io, std.mem.asBytes(&header), 0);
        try b.file.replace(io);
    }
};

pub const Cache = struct {
    io: Io,
    file: Io.File,
    source: Source,
    hit: ?Hit = null,
    frame: Frame = .{},
    build: ?Build = null,

    // The per-case arena owns buffers and interned keys through deinit.
    pub fn open(a: Allocator, io: Io, file: Io.File, dir: Text, expected: ?Text) !Cache {
        if (@import("builtin").cpu.arch.endian() != .little) return error.UnsupportedEndian;
        var canonical: [Io.Dir.max_path_bytes]u8 = undefined;
        const n = try file.realPath(io, &canonical);
        var key: Digest = undefined;
        Sha.hash(canonical[0..n], &key, .{});
        const source = try Source.read(io, file, key);
        const path = try std.fs.path.join(a, &.{ dir, &((std.fmt.bytesToHex(key, .lower)) ++ ".pevd".*) });
        var cache = Cache{ .io = io, .file = file, .source = source };
        if (Hit.open(a, io, path, source, expected)) |hit| {
            cache.hit = hit;
        } else |_| {
            cache.build = .{
                .file = try Io.Dir.cwd().createFileAtomic(io, path, .{ .make_path = true, .replace = true }),
                .encoder = .{ .a = a },
            };
        }
        return cache;
    }

    pub fn deinit(cache: *Cache) void {
        if (cache.hit) |*hit| {
            hit.map.destroy(cache.io);
            hit.file.close(cache.io);
        }
        if (cache.build) |*build| build.file.deinit(cache.io);
    }

    pub fn next(cache: *Cache, a: Allocator) !?json.Event {
        return cache.hit.?.decoder.next(a, &cache.frame);
    }

    pub fn append(cache: *Cache, event: json.Event) void {
        if (cache.build) |*build| build.append(cache.io, event) catch |err| {
            std.log.warn("evidence cache disabled: {s}", .{@errorName(err)});
            build.file.deinit(cache.io);
            cache.build = null;
        };
    }

    pub fn finish(cache: *Cache, digest: Digest) !void {
        if (!std.meta.eql(cache.source, try Source.read(cache.io, cache.file, cache.source.path_key))) return error.EvidenceChanged;
        if (cache.build) |*build| build.publish(cache.io, cache.source, digest) catch |err| {
            std.log.warn("cannot publish evidence cache: {s}", .{@errorName(err)});
        };
    }
};

test "every event and optional field survives PEVD, including signed zero and exact clocks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]json.Event{
        .{ .kind = .start, .round = 1, .tick = 0 },
        .{ .kind = .fire, .round = 1, .tick = 1, .name = "Weapon", .tower = 0xffffffff, .parent = 0, .RateFrames = 12, .animationOffsetFrames = -2, .lastEmission = -39, .animationStartedAt = -1 },
        .{
            .kind = .frame,
            .round = 1,
            .tick = 1,
            .frame = 1,
            .syncedNext = -2147483648,
            .cash = 1.0000000000000002,
            .shield = -0.0,
            .lives = 5,
            .children = &.{.{ .id = 1, .parent = 2, .model = "Pet", .x = 1.25, .y = -2, .pops = std.math.maxInt(u64), .damageDealt = 9007199254740993 }},
            .bloons = .{ .items = &.{
                .{ .id = 0, .name = "Blue", .hp = std.math.minInt(i64), .x = 1.0000001192092896, .y = -0.0, .z = 0, .distance = 9, .path = "path", .leak = 2 },
                .{ .name = "Blue", .hp = 1, .x = 0, .y = 2, .distance = 0, .path = "path", .leak = 1 },
            } },
            .shots = .{ .items = &.{.{ .id = 0xffffffff, .tower = 0, .name = "Weapon", .pierce = 3.25, .x = 1, .y = 3, .z = -3.6 }} },
        },
        .{ .kind = .end, .round = 1, .tick = 2, .children = &.{}, .shots = .{ .items = &.{} } },
        .{ .kind = .victory, .round = 1, .tick = 2 },
        .{ .kind = .defeat, .round = 1, .tick = 2 },
    };
    var encoder = Encoder{ .a = a };
    for (events) |event| try encoder.append(event);
    const size = encoder.buf.items.len;
    try encoder.writeTable();
    var decoder = try Decoder.init(a, encoder.buf.items, size);
    for (events) |expected| {
        const actual = (try decoder.next(a, null)).?;
        try std.testing.expectEqualDeep(expected, actual);
        if (actual.kind == .frame) {
            try std.testing.expectEqual(@as(u64, 1 << 63), @as(u64, @bitCast(actual.shield.?)));
            try std.testing.expectEqual(@as(u32, 1 << 31), @as(u32, @bitCast(actual.bloons.?.items[0].y)));
        }
    }
    try std.testing.expect(try decoder.next(a, null) == null);
}

test "source metadata, report binding, atomic publication and corrupt payloads" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(io, &buf)];
    const raw = "{\"kind\":\"start\",\"round\":1,\"tick\":0}\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "frames", .data = raw });
    const file = try tmp.dir.openFile(io, "frames", .{});
    defer file.close(io);
    var digest: Digest = undefined;
    Sha.hash(raw, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    const event = try json.parse(a, raw);
    var path: [69]u8 = undefined;
    {
        var partial = try Cache.open(a, io, file, dir, &hex);
        defer partial.deinit();
        path = std.fmt.bytesToHex(partial.source.path_key, .lower) ++ ".pevd".*;
        partial.append(event);
    }
    {
        var build = try Cache.open(a, io, file, dir, &hex);
        defer build.deinit();
        try std.testing.expect(build.hit == null);
        build.append(event);
        try build.finish(digest);
    }
    {
        var hit = try Cache.open(a, io, file, dir, &hex);
        defer hit.deinit();
        try std.testing.expect(hit.hit != null);
        try std.testing.expectEqualDeep(event, (try hit.next(a)).?);
        try std.testing.expect(try hit.next(a) == null);
        var changed = hit.source;
        changed.mtime[0] ^= 1;
        try std.testing.expectError(error.StaleEvidence, Hit.open(a, io, try std.fs.path.join(a, &.{ dir, &path }), changed, &hex));
    }
    {
        var bad_hash = try Cache.open(a, io, file, dir, "0000000000000000000000000000000000000000000000000000000000000000");
        defer bad_hash.deinit();
        try std.testing.expect(bad_hash.hit == null);
    }
    {
        const corrupt = try tmp.dir.openFile(io, &path, .{ .mode = .read_write });
        defer corrupt.close(io);
        try corrupt.writePositionalAll(io, "!", @sizeOf(Header));
    }
    {
        var rebuild = try Cache.open(a, io, file, dir, &hex);
        defer rebuild.deinit();
        try std.testing.expect(rebuild.hit == null);
        rebuild.append(event);
        try rebuild.finish(digest);
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "frames", .data = raw ++ raw });
    const updated = try tmp.dir.openFile(io, "frames", .{});
    defer updated.close(io);
    var stale = try Cache.open(a, io, updated, dir, &hex);
    defer stale.deinit();
    try std.testing.expect(stale.hit == null);
}

test "motion residual widths, removal, metadata and float bits round trip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var encoder = Encoder{ .a = a };
    var row = Shot{ .id = 2, .name = has_id, .tower = 3, .pierce = 1, .x = 1, .y = -0.0, .z = 0 };
    var removed = row;
    removed.id = 1;
    try encoder.shots.begin(a, 2);
    try encoder.shots.encode(&encoder, removed);
    try encoder.shots.encode(&encoder, row);
    const bits = [_]u32{ 0x3f800000, 0x3f800001, 0x3f800002, 0x3f800402, 0x80000000, 0, 0x7f7fffff };
    var rows: [bits.len]Shot = undefined;
    for (bits, &rows, 0..) |x, *dest, i| {
        row.x = @bitCast(x);
        if (i == bits.len - 1) row.pierce = -0.0;
        dest.* = row;
        try encoder.shots.begin(a, 1);
        try encoder.shots.encode(&encoder, row);
    }
    var cursor = Cursor{ .rest = encoder.buf.items };
    var shots = Actors(Shot){};
    try shots.begin(a, 2);
    _ = try shots.decode(&cursor);
    _ = try shots.decode(&cursor);
    for (&rows) |*expected| {
        try shots.begin(a, 1);
        const decoded = try shots.decode(&cursor);
        try std.testing.expectEqualSlices(u8, std.mem.asBytes(expected), std.mem.asBytes(&decoded));
    }
    try std.testing.expectEqual(0, cursor.rest.len);
    try shots.begin(a, 1);
    cursor.rest = &.{1};
    try std.testing.expectError(error.InvalidEvidenceCache, shots.decode(&cursor));
    cursor.rest = &.{0xff};
    try std.testing.expectError(error.InvalidEvidenceCache, shots.decode(&cursor));
}

test "borrowed cache rows keep absent fields distinct and validate string indices" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var encoder = Encoder{ .a = a };
    try encoder.append(.{
        .kind = .frame,
        .round = 1,
        .tick = 1,
        .shots = .{ .items = &.{
            .{ .name = "Dart", .tower = 1, .x = 0, .y = 0, .pierce = 1 },
            .{ .name = "Dart", .id = 0, .z = 0, .tower = 1, .x = 0, .y = 0, .pierce = 1 },
        } },
    });
    const size = encoder.buf.items.len;
    try encoder.writeTable();
    var frame: Frame = .{};
    var decoder = try Decoder.init(a, encoder.buf.items, size);
    _ = try decoder.next(a, &frame);
    try std.testing.expect(frame.bloons == null);
    const first = actor(&frame.shots.?[0]);
    const second = actor(&frame.shots.?[1]);
    try std.testing.expect(first.id == null and first.z == null);
    try std.testing.expect(second.id == 0 and second.z == 0 and first.name == second.name);
    var missing = try Decoder.init(a, encoder.buf.items[0..size], size);
    try std.testing.expectError(error.InvalidEvidenceCache, missing.next(a, &frame));
}
