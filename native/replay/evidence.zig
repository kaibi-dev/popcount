//! Streaming, post-tick observer checks. Compare multisets so factory order
//! and session-local entity IDs do not affect a match. Internal checks also
//! compare per-actor history classes and ordered, owner-bound fire events.
const std = @import("std");
const Io = std.Io;
const observe = @import("observe.zig");
const carrier = @import("../towers/air/carrier.zig");
const Companion = @import("../towers/heroes/hero.zig").Companion;
const Leashed = @import("../sim/binding.zig").Leashed;
const Phoenix = @import("../towers/subtower.zig").Phoenix;
const wards = @import("../towers/abilities/ward.zig");
const sentry = @import("../towers/sentry.zig");
const Match = @import("../sim/match.zig").Match;
const Allocator = std.mem.Allocator;
const Text = []const u8;
pub const Ids = std.AutoHashMapUnmanaged(i64, i64);
pub const Report = struct {
    round: u32,
    ticks: u32 = 0,
    sampledFrames: u32 = 0,
    bloonStates: u64 = 0,
    shotStates: u64 = 0,
    bloonHeights: u64 = 0,
    shotHeights: u64 = 0,
    weaponFires: u64 = 0,
    weaponClocks: u64 = 0,
    rngTicks: u64 = 0,
    orderedFires: u64 = 0,
    fireOwners: u64 = 0,
    planeStates: u64 = 0,
    planeSpawns: u64 = 0,
    sentryStates: u64 = 0,
    sentrySpawns: u64 = 0,
    projectileNames: u64 = 0,
    bloonContinuations: u64 = 0,
    shotContinuations: u64 = 0,
};
const json = @import("evidence_json.zig");
const Event = json.Event;
const Child = json.Child;
const cache = @import("evidence_cache.zig");
test "native weapon clock can precede tick zero" {
    const event = try std.json.parseFromSlice(Event, std.testing.allocator,
        \\{"kind":"fire","round":500,"tick":45,"lastEmission":-39}
    , .{});
    defer event.deinit();
    try std.testing.expectEqual(@as(i32, -39), event.value.lastEmission.?);
}

const Bloon = struct { id: u32, history: u32 = 0, layer: u32, path: u32, hp: u32, distance: f32, x: f32, y: f32, z: f32, leak: f32 };
const Shot = struct { id: u32, history: u32 = 0, name: u32, tower: i64, pierce: f32, x: f32, y: f32, z: f32 };
const Fire = @import("../towers/weapon.zig").Fire;

// IDs are local to each engine. Give actors with identical histories the
// same label until they diverge, so a tie never imposes arbitrary ID order.
// Only the last frame is retained. Zero means absent on the preceding tick.
const History = struct {
    // Entity IDs are normally consecutive. Multiplication permutes their
    // low bits without hashing a four-byte slice on every lookup.
    const Context = struct {
        pub fn hash(_: @This(), id: u32) u64 {
            return @as(u64, id ^ (id >> 16)) *% 0x9e3779b97f4a7c15;
        }
        pub fn eql(_: @This(), a: u32, b: u32) bool {
            return a == b;
        }
    };
    const Map = std.HashMapUnmanaged(u32, u32, Context, std.hash_map.default_max_load_percentage);
    const Bucket = struct { label: u32 = 0, remaining: u32 = 0 };
    buckets: std.ArrayList(Bucket) = .empty,
    labels: std.ArrayList(u32) = .empty,
    simulated: Map = .empty,
    observed: Map = .empty,

    fn clear(h: *History) void {
        h.simulated.clearRetainingCapacity();
        h.observed.clearRetainingCapacity();
    }

    fn deinit(h: *History) void {
        h.buckets.deinit(std.heap.smp_allocator);
        h.labels.deinit(std.heap.smp_allocator);
        h.simulated.deinit(std.heap.smp_allocator);
        h.observed.deinit(std.heap.smp_allocator);
    }

    // Assign one label to each distinct row (including previous history).
    // Hashing just locates candidates. Every match checks all fields and
    // consumes one occurrence. If probing is expensive or a row differs,
    // leave the maps untouched and use the sorted diagnostic path below.
    fn match(h: *History, comptime T: type, actual: []const T, expected: []const T, comptime order: type, continued: ?*u64, same_order: bool) !bool {
        if (actual.len == 0) return true;
        const a = std.heap.smp_allocator;
        const capacity = try std.math.ceilPowerOfTwo(usize, actual.len * 2);
        try h.buckets.resize(a, capacity);
        if (continued != null) try h.labels.resize(a, actual.len * 2);
        @memset(h.buckets.items, .{});
        for ([_][]const T{ actual, expected }, 0..) |items, side| {
            if (same_order and side == 1) break;
            for (items, 0..) |row, i| {
                // Both signs of zero compare equal in the observer.
                const x: u32 = if (row.x == 0) 0 else @bitCast(row.x);
                const y: u32 = if (row.y == 0) 0 else @bitCast(row.y);
                const hash = (x *% 0x9e3779b9) ^ (y *% 0x85ebca6b) ^ (row.history *% 0xc2b2ae35);
                var slot = (hash ^ (hash >> 16)) & (capacity - 1);
                for (0..32) |_| {
                    const bucket = &h.buckets.items[slot];
                    if (bucket.label == 0) {
                        if (side == 1) return false;
                        bucket.label = @intCast(i + 1);
                    } else if (!order.equal(row, actual[bucket.label - 1])) {
                        slot = (slot + 1) & (capacity - 1);
                        continue;
                    }
                    if (side == 0) {
                        bucket.remaining += 1;
                    } else {
                        if (bucket.remaining == 0) return false;
                        bucket.remaining -= 1;
                    }
                    if (continued != null) h.labels.items[side * items.len + i] = bucket.label;
                    break;
                } else return false;
            }
        }
        const counter = continued orelse return true;
        for (actual, expected, 0..) |x, y, i| {
            try record(&h.simulated, x.id, h.labels.items[i]);
            try record(&h.observed, y.id, h.labels.items[if (same_order) i else i + actual.len]);
            if (x.history != 0) counter.* += 1;
        }
        return true;
    }

    fn record(map: *Map, id: u32, label: u32) !void {
        const slot = try map.getOrPut(std.heap.smp_allocator, id);
        if (slot.found_existing) return error.DuplicateEntityId;
        slot.value_ptr.* = label;
    }
};

fn compareRows(comptime T: type, tag: Text, actual: []T, expected: []T, scratch: ?*History, continued: ?*u64) !void {
    const history = if (continued != null) scratch else null;
    if (actual.len != expected.len) {
        std.log.err("{s} count: simulated {d}, observed {d}", .{ tag, actual.len, expected.len });
        return error.EntityCountMismatch;
    }
    if (comptime @hasField(T, "history")) {
        if (history) |h| {
            for (actual) |*row| row.history = h.simulated.get(row.id) orelse 0;
            for (expected) |*row| row.history = h.observed.get(row.id) orelse 0;
            h.clear();
        }
    }
    const order = struct {
        fn equal(x: T, y: T) bool {
            inline for (@typeInfo(T).@"struct".field_names) |k| {
                if (comptime std.mem.eql(u8, k, "id")) continue;
                const a = @field(x, k);
                const b = @field(y, k);
                if (@TypeOf(a) == Text) {
                    if (!std.mem.eql(u8, a, b)) return false;
                } else if (a != b) return false;
            }
            return true;
        }

        fn less(_: void, x: T, y: T) bool {
            inline for (@typeInfo(T).@"struct".field_names) |k| {
                if (comptime std.mem.eql(u8, k, "id")) continue;
                if (@TypeOf(@field(x, k)) == Text) {
                    const cmp = std.mem.order(u8, @field(x, k), @field(y, k));
                    if (cmp != .eq) return cmp == .lt;
                } else if (@field(x, k) != @field(y, k)) return @field(x, k) < @field(y, k);
            }
            return false;
        }
    };
    // IDs are local. Compare the full rows in factory order first. On an
    // ordered hit, continuity still needs one pass to label ties and reject
    // duplicate IDs. Unordered rows consume exact multiset counts instead
    // of sorting the two complete arrays on every tick.
    const same_order = for (actual, expected) |x, y| {
        if (!order.equal(x, y)) break false;
    } else true;
    if (same_order and history == null) return;
    if (comptime @hasField(T, "history")) {
        if (try scratch.?.match(T, actual, expected, order, continued, same_order)) return;
    }
    if (actual.len > 1) {
        std.mem.sortUnstable(T, actual, {}, order.less);
        std.mem.sortUnstable(T, expected, {}, order.less);
    }
    for (actual, expected) |x, y| if (!order.equal(x, y) and (order.less({}, x, y) or order.less({}, y, x))) {
        inline for (@typeInfo(T).@"struct".field_names) |k| {
            if (comptime std.mem.eql(u8, k, "id")) continue;
            const a = @field(x, k);
            const b = @field(y, k);
            if (@TypeOf(a) == Text) {
                if (!std.mem.eql(u8, a, b)) {
                    std.log.err("{s}.{s}: simulated {s}, observed {s}", .{ tag, k, a, b });
                    break;
                }
            } else if (a != b) {
                std.log.err("{s}.{s}: simulated {d}, observed {d}", .{ tag, k, a, b });
                break;
            }
        }
        return error.EntityMismatch;
    };
    if (comptime @hasField(T, "history")) {
        if (history) |h| {
            var label: u32 = 0;
            for (actual, expected, 0..) |x, y, i| {
                if (i == 0 or order.less({}, actual[i - 1], x)) label += 1;
                try History.record(&h.simulated, x.id, label);
                try History.record(&h.observed, y.id, label);
                if (x.history != 0) continued.?.* += 1;
            }
        }
    }
}

// Older observer builds captured only planar coordinates. Keep the public
// Frame ABI intact and sample height alongside the same live actor.
fn heightPresent(q: anytype) bool {
    return if (@hasField(@TypeOf(q.*), "row")) cache.actor(q).z != null else q.z != null;
}

fn hasHeight(actors: anytype) !bool {
    if (actors.len == 0) return false;
    const present = heightPresent(&actors[0]);
    for (actors[1..]) |*actor| if (heightPresent(actor) != present) return error.PartialHeightEvidence;
    return present;
}

test "an observed zero height is evidence and partial heights fail" {
    const Actor = struct { z: ?f32 = null };
    try std.testing.expect(!try hasHeight(&[_]Actor{}));
    try std.testing.expect(!try hasHeight(&[_]Actor{ .{}, .{} }));
    try std.testing.expect(try hasHeight(&[_]Actor{ .{ .z = 0 }, .{ .z = -3.6 } }));
    try std.testing.expectError(error.PartialHeightEvidence, hasHeight(&[_]Actor{ .{}, .{ .z = 0 } }));
}

// A projectile can outlive its source. Once destroyed, the observer
// reports the world sentinel instead of the tower ID. Resolve that
// owner using observed shot history or a unique final emission.
const SentryShots = struct {
    previous: History.Map = .empty,
    current: History.Map = .empty,
    missiles: History.Map = .empty,
    volleys: std.ArrayList(Volley) = .empty,
    volley: usize = 0,
    payloads: History.Map = .empty,
    exhausted: History.Map = .empty,

    const Volley = struct { raw: u32, index: usize, remaining: u32 = 1, payload: ?u32 = null };

    fn addVolley(self: *SentryShots, raw: u32, index: usize) !void {
        try self.volleys.append(std.heap.smp_allocator, .{ .raw = raw, .index = index });
    }

    fn clearVolleys(self: *SentryShots) void {
        self.volleys.clearRetainingCapacity();
        self.volley = 0;
    }

    fn deinit(self: *SentryShots) void {
        self.payloads.deinit(std.heap.smp_allocator);
        self.exhausted.deinit(std.heap.smp_allocator);
        self.volleys.deinit(std.heap.smp_allocator);
        self.missiles.deinit(std.heap.smp_allocator);
        self.previous.deinit(std.heap.smp_allocator);
        self.current.deinit(std.heap.smp_allocator);
    }

    fn begin(self: *SentryShots) void {
        self.exhausted.clearRetainingCapacity();
        std.mem.swap(History.Map, &self.previous, &self.current);
        self.current.clearRetainingCapacity();
    }

    // A UCAV missile can make contact after its tower has gone.
    // CreateProjectileOnContact (fc89d0) gives the explosion a new ID.
    // Consume one vanished missile per explosion, rejecting mixed owners.
    fn explosion(self: *SentryShots, retired: *const Ids, shot: u32) !i64 {
        var missiles = self.missiles.iterator();
        var source: ?u32 = null;
        var raw: u32 = undefined;
        while (missiles.next()) |entry| {
            const child = entry.value_ptr.*;
            if (!retired.contains(child)) continue;
            if (source != null and raw != child) return error.AmbiguousProjectileOwner;
            source = entry.key_ptr.*;
            raw = child;
        }
        _ = self.missiles.remove(source orelse return error.UnknownWorldProjectile);
        try History.record(&self.current, shot, raw);
        return retired.get(raw).?;
    }

    fn payload(self: *SentryShots, retired: *const Ids, shot: u32, name: u32) !?i64 {
        if (self.previous.contains(shot)) return null;
        var it = self.exhausted.iterator();
        var source: ?u32 = null;
        while (it.next()) |entry| {
            if (entry.value_ptr.* != name) continue;
            if (source != null) return error.AmbiguousProjectileOwner;
            source = entry.key_ptr.*;
        }
        const parent = source orelse return null;
        const raw = self.previous.get(parent) orelse return error.UnknownWorldProjectile;
        _ = self.exhausted.remove(parent);
        try History.record(&self.current, shot, raw);
        return retired.get(raw) orelse error.UnknownWorldProjectile;
    }

    fn resolve(self: *SentryShots, retired: *const Ids, id: ?u32) !i64 {
        const shot = id orelse return error.UnknownWorldProjectile;
        // Projectile.OnTowerDestroyed (fb3260) can clear the source
        // between an observed final emission and its first frame.
        const child = self.previous.get(shot) orelse blk: {
            if (self.volley >= self.volleys.items.len) return error.UnknownWorldProjectile;
            const next = &self.volleys.items[self.volley];
            if (next.remaining == 0) return error.UnknownWorldProjectile;
            if (next.payload) |name| try History.record(&self.payloads, shot, name);
            next.remaining -= 1;
            if (next.remaining == 0) self.volley += 1;
            break :blk next.raw;
        };
        const owner = retired.get(child) orelse return error.UnknownWorldProjectile;
        try History.record(&self.current, shot, child);
        return owner;
    }
};

test "a sacrificed supplier's last fire binds exactly one new shot" {
    var shots = SentryShots{};
    try shots.addVolley(16, 0);
    defer shots.deinit();
    var retired: Ids = .empty;
    defer retired.deinit(std.testing.allocator);
    try retired.put(std.testing.allocator, 16, 2);
    try std.testing.expectEqual(2, try shots.resolve(&retired, 88));
    try std.testing.expectError(error.UnknownWorldProjectile, shots.resolve(&retired, 89));
    shots.begin();
    try std.testing.expectEqual(2, try shots.resolve(&retired, 88));
}

test "retired volleys consume exact ordered counts and unique child evidence" {
    var shots = SentryShots{};
    defer shots.deinit();
    var retired: Ids = .empty;
    defer retired.deinit(std.testing.allocator);
    try retired.put(std.testing.allocator, 19, 3);
    try retired.put(std.testing.allocator, 15, 4);
    try shots.addVolley(19, 0);
    try shots.addVolley(15, 1);
    shots.volleys.items[0].remaining = 2;
    shots.volleys.items[0].payload = 81;
    try std.testing.expectError(error.UnknownWorldProjectile, shots.resolve(&retired, null));
    try std.testing.expectEqual(3, try shots.resolve(&retired, 40));
    try std.testing.expectEqual(3, try shots.resolve(&retired, 41));
    try std.testing.expectEqual(4, try shots.resolve(&retired, 42));
    try std.testing.expectError(error.UnknownWorldProjectile, shots.resolve(&retired, 43));
    shots.begin();
    try History.record(&shots.exhausted, 40, shots.payloads.get(40).?);
    try History.record(&shots.exhausted, 41, shots.payloads.get(41).?);
    try std.testing.expectError(error.AmbiguousProjectileOwner, shots.payload(&retired, 43, 81));
    _ = shots.exhausted.remove(40);
    try std.testing.expectEqual(null, try shots.payload(&retired, 43, 80));
    try std.testing.expectEqual(3, (try shots.payload(&retired, 43, 81)).?);
    try std.testing.expectEqual(null, try shots.payload(&retired, 44, 81));
    try std.testing.expectEqual(4, try shots.resolve(&retired, 42));
    try std.testing.expectError(error.DuplicateEntityId, shots.resolve(&retired, 42));
}

test "a detached UCAV explosion consumes one retired missile" {
    var shots = SentryShots{};
    defer shots.deinit();
    var retired: Ids = .empty;
    defer retired.deinit(std.testing.allocator);
    try retired.put(std.testing.allocator, 15, Companion.base);
    try retired.put(std.testing.allocator, 16, Companion.base + 1);
    try History.record(&shots.missiles, 77, 15);
    try History.record(&shots.missiles, 78, 16);
    try std.testing.expectError(error.AmbiguousProjectileOwner, shots.explosion(&retired, 79));
    _ = shots.missiles.remove(78);
    try std.testing.expectEqual(@as(i64, Companion.base), try shots.explosion(&retired, 79));
    try std.testing.expectError(error.UnknownWorldProjectile, shots.explosion(&retired, 80));
    shots.begin();
    try std.testing.expectEqual(@as(i64, Companion.base), try shots.resolve(&retired, 79));
}

test "detached shots require continuous ID and the same retired child" {
    var shots = SentryShots{};
    defer shots.deinit();
    var retired: Ids = .empty;
    defer retired.deinit(std.testing.allocator);
    try History.record(&shots.current, 77, 15);
    shots.begin();
    try retired.put(std.testing.allocator, 16, sentry.key(6));
    try std.testing.expectError(error.UnknownWorldProjectile, shots.resolve(&retired, 77));
    try retired.put(std.testing.allocator, 15, sentry.key(5));
    try std.testing.expectError(error.UnknownWorldProjectile, shots.resolve(&retired, null));
    try std.testing.expectError(error.UnknownWorldProjectile, shots.resolve(&retired, 78));
    try std.testing.expectEqual(sentry.key(5), try shots.resolve(&retired, 77));
    try std.testing.expectError(error.DuplicateEntityId, shots.resolve(&retired, 77));
    shots.begin();
    try std.testing.expectEqual(sentry.key(5), try shots.resolve(&retired, 77));
    shots.begin();
    shots.begin();
    try std.testing.expectError(error.UnknownWorldProjectile, shots.resolve(&retired, 77));
}

const Definition = @import("../catalog/catalog.zig").Definition;
const none = @import("../catalog/model.zig").none;

fn layerId(d: *const Definition, name: Text) ?u32 {
    for (d.info, 0..) |item, i| if (std.mem.eql(u8, item.name, name)) return @intCast(i);
    return null;
}

fn pathId(d: *const Definition, name: Text) ?u32 {
    for (d.lanes, 0..) |lane, i| if (std.mem.eql(u8, lane, name)) return @intCast(i);
    return null;
}

// PEVD IDs are local to one file. Bind them to this catalog once, leaving
// unresolved entries for non-layer names and filtered factory tombstones.
const Symbols = struct {
    const Binding = struct { layer: ?u32, path: ?u32, name: u32 };
    const Attack = struct { projectile: u32 = none, orbit: u32 = none, weapon: u32 = none, attack: u32 = none };
    bound: bool = false,
    arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator),
    names: std.StringArrayHashMapUnmanaged(void) = .empty,
    bindings: []Binding = &.{},
    attacks: []Attack = &.{},
    missile: u32 = none,
    prep: u32 = none,
    explosion: u32 = none,
    latch: u32 = none,
    uav: u32 = none,

    fn intern(t: *Symbols, name: Text) !u32 {
        const a = t.arena.allocator();
        const entry = try t.names.getOrPut(a, name);
        if (!entry.found_existing) entry.key_ptr.* = try a.dupe(u8, name);
        return @intCast(entry.index);
    }

    fn bind(t: *Symbols, d: *const Definition, table: []const Text, models: bool) !void {
        const a = t.arena.allocator();
        t.bindings = try a.alloc(Binding, table.len);
        for (table, t.bindings) |name, *slot| slot.* = .{
            .layer = layerId(d, name),
            .path = pathId(d, name),
            .name = try t.intern(name),
        };
        t.missile = try t.intern("ProjectileModel_UCAVMissile");
        t.prep = try t.intern("ProjectileModel_PreGamePrep");
        t.explosion = try t.intern("ProjectileModel_Explosion");
        t.latch = try t.intern("ProjectileModel_BloonFollowProjectile");
        t.uav = try t.intern("AttackModel_UAV");
        if (models) {
            t.attacks = try a.alloc(Attack, d.setup.attacks.len);
            @memset(t.attacks, .{});
        }
        t.bound = true;
    }

    fn observed(t: *Symbols, name: anytype) !u32 {
        return if (@TypeOf(name) == u32) t.bindings[name].name else t.intern(name);
    }

    // Only base attacks are immutable across rounds. Resolve runtime
    // variants by value, since a later world can reuse their indices.
    fn simulated(t: *Symbols, world: anytype, id: u32, comptime field: []const u8) !u32 {
        const slot = if (id < t.attacks.len) &@field(t.attacks[id], field) else null;
        if (slot) |v| if (v.* != none) return v.*;
        const payload = world.attack(id);
        const name = if (comptime std.mem.eql(u8, field, "attack"))
            payload.attack_name
        else if (comptime std.mem.eql(u8, field, "weapon"))
            payload.weapon_name
        else if (comptime std.mem.eql(u8, field, "orbit"))
            (payload.get(.orbit_display) orelse return error.MissingOrbitModel).projectile
        else if (payload.get(.missile)) |missile|
            if (missile.area != null) "ProjectileModel_OriginProjectile" else "ProjectileModel_KineticChargeProjectile"
        else
            payload.projectile_name;
        if (name.len == 0 and comptime !std.mem.eql(u8, field, "attack")) return if (comptime std.mem.eql(u8, field, "weapon")) error.MissingWeaponName else error.MissingProjectileName;
        const index = try t.intern(name);
        if (slot) |v| v.* = index;
        return index;
    }
};

fn rows(s: *Stream, m: *const Match, ids: *const Ids, view: observe.Frame, event: Event, report: *Report) !void {
    if (s.evidence_cache) |*entry| if (entry.hit != null) {
        try bloonRows(s, m, view, entry.frame.bloons orelse return error.MissingBloons, report);
        return shotRows(s, m, ids, view, entry.frame.shots orelse return error.MissingShots, report);
    };
    try bloonRows(s, m, view, (event.bloons orelse return error.MissingBloons).items, report);
    return shotRows(s, m, ids, view, (event.shots orelse return error.MissingShots).items, report);
}

fn bloonRows(s: *Stream, m: *const Match, view: observe.Frame, live: anytype, report: *Report) !void {
    const level = s.level;
    const track = s.continuity;
    const d = m.data();
    const world = if (m.world) |*w| w else return error.MissingWorld;
    const bloon_z = try hasHeight(live);
    if (level == .internal and live.len != 0 and !bloon_z) return error.MissingHeightEvidence;
    const destroyed = world.boss.destroyed.items;
    try s.bloon_rows.resize(std.heap.smp_allocator, live.len + view.bloon_count + destroyed.len);
    const expected = s.bloon_rows.items[0..live.len];
    var count: usize = 0;
    for (live) |*row| {
        const q = if (@hasField(@TypeOf(row.*), "row")) cache.actor(row) else row.*;
        if (q.hp <= 0) continue;
        const path = (if (@TypeOf(q.path) == u32) s.symbols.bindings[q.path].path else pathId(d, q.path)) orelse return error.UnknownPath;
        // Flush can leave destroyed entities in the factory's helper list.
        if (q.x == 0 and q.y == 0 and q.distance >= d.setup.paths[path].leak) continue;
        const layer = (if (@TypeOf(q.name) == u32) s.symbols.bindings[q.name].layer else layerId(d, q.name)) orelse return error.UnknownLayer;
        expected[count] = .{
            .id = if (track) q.id orelse return error.MissingEntityId else 0,
            .layer = layer,
            .path = path,
            .hp = std.math.cast(u32, q.hp) orelse return error.InvalidHealth,
            .x = q.x,
            .y = q.y,
            .z = q.z orelse 0,
            .distance = q.distance,
            .leak = q.leak,
        };
        count += 1;
    }
    const actual = s.bloon_rows.items[live.len..];
    for (actual[0..view.bloon_count], world.bloons.items) |*b, *actor| {
        const layer = &world.data.layers[actor.layer];
        b.* = .{
            .id = actor.id,
            .layer = actor.layer,
            .path = actor.path,
            .hp = actor.health(),
            .x = actor.pos.x,
            .y = actor.pos.y,
            .z = if (bloon_z) @import("../bloons/geometry.zig").height(actor, world) else 0,
            .distance = actor.distance,
            .leak = @floatFromInt(layer.below +| layer.hp),
        };
    }
    // Compare detached factory rows with the same exact fields and
    // continuity checks as live rows, including zero XYZ and retained HP.
    for (actual[view.bloon_count..], destroyed) |*b, actor| {
        const layer = world.data.layers[actor.layer];
        b.* = .{ .id = actor.id, .layer = actor.layer, .path = actor.path, .hp = actor.hp, .distance = actor.distance, .x = 0, .y = 0, .z = 0, .leak = @floatFromInt(layer.below +| layer.hp) };
    }
    try compareRows(Bloon, "bloon", actual, expected[0..count], &s.bloons, if (track) &report.bloonContinuations else null);
    if (bloon_z) report.bloonHeights += count;
}

fn shotRows(s: *Stream, m: *const Match, ids: *const Ids, view: observe.Frame, shots: anytype, report: *Report) !void {
    const level = s.level;
    const track = s.continuity;
    const models = level != .standard;
    const world = if (m.world) |*w| w else return error.MissingWorld;
    const shot_z = try hasHeight(shots);
    if (level == .internal and shots.len != 0 and !shot_z) return error.MissingHeightEvidence;
    var shot_count = view.shot_count;
    const powers = @import("../powers/power_inventory.zig");
    for (world.economy.pickups.items) |p| shot_count += @intFromBool(p.owner == powers.owner and p.drop != null and p.projectile != null);
    if (world.dragging) for (world.cycles[0..world.data.firing]) |*cycle| {
        shot_count += @intFromBool(cycle.latch != null);
    };
    try s.shot_rows.resize(std.heap.smp_allocator, shots.len + shot_count);
    const observed = s.shot_rows.items[0..shots.len];
    var count: usize = 0;
    s.sentry_shots.begin();
    s.sentry_shots.missiles.clearRetainingCapacity();
    if (s.retired.count() != 0) for (shots) |*row| {
        const q = if (@hasField(@TypeOf(row.*), "row")) cache.actor(row) else row.*;
        // A zero-pierce tombstone ties the child emission to a live
        // missile from the immediately preceding observation.
        if (q.tower != 0xffffffff or q.x != 0 or q.y != 0) continue;
        const id = q.id orelse continue;
        if (s.sentry_shots.payloads.fetchRemove(id)) |entry| {
            if (s.sentry_shots.previous.contains(id)) try History.record(&s.sentry_shots.exhausted, id, entry.value);
        }
        if (q.pierce != 0) continue;
        if (try s.symbols.observed(q.name) != s.symbols.missile) continue;
        if (s.sentry_shots.previous.get(id)) |child| try History.record(&s.sentry_shots.missiles, id, child);
    };
    // Ownership bindings cannot change within this frame. Consecutive
    // projectiles from one volley share the same resolved tower.
    var last_raw: u32 = 0xffffffff;
    var last_owner: i64 = undefined;
    for (shots) |*row| {
        const q = if (@hasField(@TypeOf(row.*), "row")) cache.actor(row) else row.*;
        const owner = if (q.tower == 0xffffffff) blk: {
            if (q.x == 0 and q.y == 0) continue;
            if (try s.symbols.observed(q.name) == s.symbols.prep) break :blk @as(i64, -1);
            for (m.data().powers) |power| {
                if (power.kind == .CashDrop and try s.symbols.observed(q.name) == try s.symbols.intern(powers.collectable)) break :blk powers.owner;
                if (!power.kind.track()) continue;
                if (try s.symbols.observed(q.name) == try s.symbols.simulated(world, power.attack.?, "projectile"))
                    break :blk @import("../powers/power_inventory.zig").owner;
            }
            if (q.id) |id| if (!s.sentry_shots.previous.contains(id) and try s.symbols.observed(q.name) == s.symbols.explosion) {
                break :blk try s.sentry_shots.explosion(&s.retired, id);
            };
            if (q.id) |id| if (try s.sentry_shots.payload(&s.retired, id, try s.symbols.observed(q.name))) |key| break :blk key;
            break :blk try s.sentry_shots.resolve(&s.retired, q.id);
        } else if (last_raw == q.tower) last_owner else blk: {
            last_raw = q.tower;
            last_owner = ids.get(q.tower) orelse s.retired.get(q.tower) orelse return error.UnknownProjectileOwner;
            break :blk last_owner;
        };
        if (q.tower != 0xffffffff) {
            if (q.id) |id| try History.record(&s.sentry_shots.current, id, q.tower);
        }
        observed[count] = .{ .id = if (track) q.id orelse return error.MissingEntityId else 0, .name = if (models) try s.symbols.observed(q.name) else 0, .tower = owner, .pierce = q.pierce, .x = q.x, .y = q.y, .z = q.z orelse 0 };
        count += 1;
    }
    report.shotStates += shot_count;
    const simulated = s.shot_rows.items[shots.len..];
    const active = world.shots.items.len;
    for (simulated[0..active], world.shots.items) |*p, *actor| {
        const name = if (!models) 0 else if (actor.orbit_index != none)
            try s.symbols.simulated(world, actor.attack, "orbit")
        else
            try s.symbols.simulated(world, actor.attack, "projectile");
        const pet = if (s.child_evidence == true) Leashed.get(m, &world.data.weapons[actor.weapon]) else null;
        const companion = if (s.child_evidence == true) Companion.get(m, actor.weapon) else null;
        const owner = if (companion != null and (if (world.corvus) |c| actor.motion.spirit != null or @import("../towers/heroes/corvus.zig").childAttack(&c, world, actor.attack) else try s.symbols.simulated(world, actor.attack, "attack") != s.symbols.uav))
            companion.?.key
        else if (actor.sentry != @import("../catalog/model.zig").none)
            sentry.key(actor.sentry)
        else if (pet) |child|
            child.key
        else if (world.cycles[actor.weapon].plane) |plane| plane.key else Phoenix.weaponOwner(world.data.weapons[actor.weapon], world.data.aircraft);
        p.* = .{ .id = actor.id, .name = name, .tower = owner, .pierce = actor.pierce, .x = actor.pos.x, .y = actor.pos.y, .z = if (shot_z) actor.height else 0 };
    }
    var next = active;
    for (world.economy.pickups.items) |pickup| {
        if (pickup.owner != powers.owner and (pickup.trap == null or pickup.drop != null)) continue; // Farm and supply shots are in the projectile factory.
        const full = pickup.projectile orelse continue;
        if (models and full.model.name.len == 0) return error.MissingProjectileName;
        simulated[next] = .{ .id = full.id, .name = if (models) try s.symbols.intern(full.model.name) else 0, .tower = pickup.owner, .pierce = full.model.pierce, .x = pickup.pos.x, .y = pickup.pos.y, .z = if (shot_z) pickup.start_z else 0 };
        next += 1;
    }
    if (world.dragging) for (world.cycles[0..world.data.firing], world.data.weapons[0..world.data.firing]) |*cycle, *weapon| {
        const latch = cycle.latch orelse continue;
        const pet = if (s.child_evidence == true) Leashed.get(m, weapon) else null;
        const owner = if (pet) |child| child.key else weapon.owner;
        simulated[next] = .{ .id = latch.id, .name = if (models) s.symbols.latch else 0, .tower = owner, .pierce = 1, .x = latch.pos.x, .y = latch.pos.y, .z = if (shot_z) latch.height else 0 };
        next += 1;
    };
    if (models) report.projectileNames += count;
    try compareRows(Shot, "shot", simulated, observed[0..count], &s.shots, if (track) &report.shotContinuations else null);
    if (shot_z) report.shotHeights += count;
}

// Optional diagnostics keep simulation independent and never turn a
// mismatch into a pass. Stop on missing evidence or a broken timeline.
pub const Audit = struct {
    checkedTicks: u32 = 0,
    mismatchedFrames: u32 = 0,
    firstMismatch: ?u32 = null,
    lastMismatch: ?u32 = null,
    sentrySpawns: u64 = 0,
    sentryStates: u64 = 0,
    samples: [16]?u32 = @splat(null),

    fn mismatch(self: *Audit, tick_id: u32) void {
        if (self.firstMismatch == null) self.firstMismatch = tick_id;
        self.lastMismatch = tick_id;
        if (self.mismatchedFrames < self.samples.len) self.samples[self.mismatchedFrames] = tick_id;
        self.mismatchedFrames += 1;
    }
};

fn bindPet(a: Allocator, ids: *Ids, retired: *const Ids, observed: []const Child, child: Leashed) !void {
    var found: ?Child = null;
    for (observed) |row| {
        if (!std.mem.eql(u8, row.model, child.name) or ids.get(row.parent) != child.weapon.owner) continue;
        if (row.x != child.pet.pos.x or row.y != child.pet.pos.y) {
            std.log.err("{s} position: simulated ({d}, {d}), observed ({d}, {d})", .{ child.name, child.pet.pos.x, child.pet.pos.y, row.x, row.y });
            return error.PetPositionMismatch;
        }
        if (found != null) return error.AmbiguousPet;
        found = row;
    }
    const row = found orelse return error.MissingPet;
    if (retired.contains(row.id)) return error.ReusedPetId;
    if (ids.get(row.id)) |key| {
        if (key != child.key) return error.PetIdentityMismatch;
    } else {
        var keys = ids.valueIterator();
        while (keys.next()) |key| if (key.* == child.key) return error.PetIdentityMismatch;
        try ids.put(a, row.id, child.key);
    }
    if (child.pet.damage != row.damageDealt or child.pet.pops != row.pops) {
        std.log.err("{s} damage/pops: simulated {d}/{d}, observed {d}/{d}", .{ child.name, child.pet.damage, child.pet.pops, row.damageDealt, row.pops });
        return error.PetStatsMismatch;
    }
}

pub const Hook = struct {
    ctx: *anyopaque,
    at: *const fn (ctx: *anyopaque, tick: u32) anyerror!void,
};

pub const Stream = struct {
    audit: ?*Audit = null,
    reader: *Io.Reader,
    evidence_cache: ?cache.Cache = null,
    eof: bool = false,
    bloons: History = .{},
    shots: History = .{},
    bloon_rows: std.ArrayList(Bloon) = .empty,
    shot_rows: std.ArrayList(Shot) = .empty,
    retired: Ids = .empty,
    sentry_shots: SentryShots = .{},
    child_evidence: ?bool = null,
    had_children: bool = false,
    level: @import("reference.zig").Level = .standard,
    continuity: bool = false,
    expected_hash: ?Text = null,
    hasher: std.crypto.hash.sha2.Sha256 = .init(.{}),
    has_rng: ?bool = null,
    names: std.ArrayList(u32) = .empty,
    symbols: Symbols = .{},
    scratch: std.heap.ArenaAllocator = .init(std.heap.smp_allocator),
    pending: std.ArrayList(Fire) = .empty,
    clocks: bool = false,
    last_round: u32 = 0,
    last_tick: u32 = 0,
    line: usize = 0,

    pub fn deinit(s: *Stream) void {
        if (s.evidence_cache) |*entry| entry.deinit();
        s.bloons.deinit();
        s.shots.deinit();
        s.bloon_rows.deinit(std.heap.smp_allocator);
        s.shot_rows.deinit(std.heap.smp_allocator);
        s.sentry_shots.deinit();
        s.retired.deinit(std.heap.smp_allocator);
        s.scratch.deinit();
        s.names.deinit(std.heap.smp_allocator);
        s.symbols.arena.deinit();
        s.pending.deinit(std.heap.smp_allocator);
    }

    fn next(s: *Stream) !?Event {
        _ = s.scratch.reset(.retain_capacity);
        const a = s.scratch.allocator();
        const hit = if (s.evidence_cache) |*entry| entry.hit != null else false;
        const event = (if (hit) try s.evidence_cache.?.next(a) else try s.nextRaw(a)) orelse {
            s.eof = true;
            return null;
        };
        s.line += @intFromBool(hit);
        if (event.round < s.last_round or event.tick < s.last_tick) return error.OutOfOrderEvidence;
        s.last_round = event.round;
        s.last_tick = event.tick;
        return event;
    }

    fn nextRaw(s: *Stream, a: Allocator) !?Event {
        const r = s.reader;
        // Include the delimiter only if it exists. A lost final newline
        // must invalidate the observer digest even when the JSON still parses.
        const data = r.takeDelimiterInclusive('\n') catch |err| switch (err) {
            error.ReadFailed => return err,
            error.EndOfStream => blk: {
                const tail = r.buffered();
                if (tail.len == 0) return null;
                r.toss(tail.len);
                break :blk tail;
            },
            error.StreamTooLong => blk: {
                var buf = Io.Writer.Allocating.init(a);
                _ = try r.streamDelimiterLimit(&buf.writer, '\n', .limited(64 * 1024 * 1024));
                if (r.bufferedLen() != 0) {
                    try buf.writer.writeByte('\n');
                    r.toss(1);
                }
                break :blk buf.written();
            },
        };
        s.hasher.update(data);
        s.line += 1;
        const event = try json.parse(a, data);
        if (s.evidence_cache) |*entry| entry.append(event);
        return event;
    }

    pub fn verifyHash(s: *Stream) !void {
        const digest = s.hasher.finalResult();
        if (s.expected_hash) |hash| {
            if (s.evidence_cache == null or s.evidence_cache.?.hit == null) {
                const actual = std.fmt.bytesToHex(digest, .lower);
                if (!std.mem.eql(u8, hash, &actual)) return error.FrameDigestMismatch;
            }
        }
        // The standard observer can intentionally cover extra rounds. Never
        // publish a prefix as a complete file, even without a reference.
        if (s.evidence_cache) |*entry| if (s.eof) try entry.finish(digest);
    }

    fn tick(s: *Stream, m: *Match, e: Event, result: *Report) !observe.Frame {
        try m.advance(1, true);
        const view = observe.Frame.counts(m);
        if (view.tick != e.tick) return error.TickMismatch;
        const sampled = e.syncedNext != null;
        if (s.has_rng == null) s.has_rng = sampled;
        if (s.has_rng.? != sampled or (s.level == .internal and !sampled)) return error.IncompleteRngEvidence;
        if (e.syncedNext) |expected| {
            if (m.rng.pending != expected) {
                std.log.err("synced RNG after {d} draws: simulated {d}, observed {d}", .{ m.rng.draws, m.rng.pending, expected });
                return error.RngTickMismatch;
            }
            result.rngTicks += 1;
        }
        const actual = try s.scratch.allocator().alloc(Fire, if (s.level == .standard) view.fire_count else 0);
        if (m.world) |*w| {
            if (s.level != .standard and view.fire_count != s.pending.items.len) {
                std.log.err("weapon fires: simulated {d}, observed {d}", .{ view.fire_count, s.pending.items.len });
                for (w.fires.items) |f| std.log.err("simulated {s}: owner {d}, period {d}, last {d}", .{ w.attack(f.attack).weapon_name, f.owner, f.rate, f.last });
                for (s.pending.items, s.names.items) |f, name| std.log.err("observed {s}: owner {d}, period {d}, last {d}", .{ s.symbols.names.keys()[name], f.owner, f.rate, f.last });
                return error.FireCountMismatch;
            }
            for (w.fires.items, 0..) |fire, i| {
                var ordered: Fire = undefined;
                const f = if (s.level == .standard) &actual[i] else &ordered;
                f.* = .{ .rate = fire.rate, .offset = fire.offset, .last = if (s.clocks) fire.last else 0, .started = if (s.clocks) fire.started else -1 };
                if (s.level != .standard) {
                    const name = try s.symbols.simulated(w, fire.attack, "weapon");
                    if (s.level == .internal) {
                        f.owner = fire.owner;
                        if (s.child_evidence == true) if (fire.companion != @import("../catalog/model.zig").none) {
                            f.owner = (Companion.get(m, fire.companion) orelse return error.MissingCompanion).key;
                        };
                        if (s.child_evidence == true) for (w.data.weapons[0..w.data.firing], 0..) |*weapon, slot| {
                            if (weapon.owner != fire.owner or weapon.attack != fire.attack) continue;
                            if (m.geraldo.ground(weapon.slot) != null) f.owner = (Companion.get(m, slot) orelse return error.MissingCompanion).key;
                            if (Leashed.get(m, weapon)) |child| f.owner = child.key;
                            break;
                        };
                    }
                    if (name != s.names.items[i] or !std.meta.eql(f.*, s.pending.items[i])) {
                        std.log.err("fire {d}: simulated {s} {any}, observed {s} {any}", .{ i, s.symbols.names.keys()[name], f.*, s.symbols.names.keys()[s.names.items[i]], s.pending.items[i] });
                        return error.OrderedFireMismatch;
                    }
                    result.orderedFires += 1;
                    if (s.level == .internal) result.fireOwners += 1;
                }
            }
            for (s.sentry_shots.volleys.items) |*v| {
                const fire = w.fires.items[v.index];
                const attack = w.attack(fire.attack);
                v.remaining = attack.count;
                for (attack.triggers) |trigger| if (trigger.kind == .exhaust_fraction) {
                    if (v.payload != null) return error.AmbiguousProjectileOwner;
                    v.payload = try s.symbols.simulated(w, trigger.child, "projectile");
                };
            }
        } else if (view.fire_count != 0) return error.MissingWorld;
        if (s.level == .standard) try compareRows(Fire, "fire", actual, s.pending.items, null, null) else if (view.fire_count != s.pending.items.len) return error.FireCountMismatch;
        s.names.clearRetainingCapacity();
        s.pending.clearRetainingCapacity();
        inline for (.{ "lives", "shield", "cash" }) |key| {
            const expected = @field(e, key) orelse return error.MissingEconomy;
            if (@field(view, key) != expected) {
                std.log.err("{s}: simulated {d}, observed {d}", .{ key, @field(view, key), expected });
                return error.EconomyMismatch;
            }
        }
        return view;
    }

    // Bind the opaque child ID only on its first observed tick. Each match
    // must be unique by simulated parent, child model and exact position.
    // Dead units can own projectiles in flight but cannot fire again.
    fn children(s: *Stream, a: Allocator, m: *const Match, ids: *Ids, e: Event, report: *Report) !void {
        if (s.child_evidence == null) s.child_evidence = e.children != null;
        if (s.child_evidence.? != (e.children != null)) return error.PartialChildEvidence;
        // Projectile.OnTowerDestroyed (fb3260) clears the emitter. Only
        // projectiles observed continuously can retain that child's key.
        if (m.abilities.next_child != 0x10000000) {
            var bindings = ids.iterator();
            while (bindings.next()) |entry| {
                const key = entry.value_ptr.*;
                if (key < Phoenix.summon_base or key >= sentry.key(0) or Phoenix.find(m, key) != null) continue;
                const raw = entry.key_ptr.*;
                try s.retired.put(std.heap.smp_allocator, raw, key);
                _ = ids.remove(raw);
            }
        }
        const observed = e.children orelse return;
        const world = if (m.world) |*w| w else return error.MissingWorld;
        const units = world.sentries.items;
        var planes: usize = 0;
        for (world.cycles[world.data.firing..], world.data.weapons[world.data.firing..]) |*cycle, *slot| {
            const plane = cycle.plane orelse continue;
            if (!slot.controller) continue;
            var found: ?Child = null;
            for (observed) |row| {
                if (!std.mem.eql(u8, row.model, plane.name) or ids.get(row.parent) != plane.parent) continue;
                if (ids.get(row.id)) |key| {
                    if (key != plane.key) continue;
                } else if (plane.born != world.tick) continue;
                if (row.x != plane.pos.x or row.y != plane.pos.y) return error.PlanePositionMismatch;
                if (found != null) return error.AmbiguousPlane;
                found = row;
            }
            const row = found orelse return error.MissingPlane;
            if (s.retired.contains(row.id)) return error.ReusedPlaneId;
            if (!ids.contains(row.id)) {
                try ids.put(a, row.id, plane.key);
                report.planeSpawns += 1;
            }
            if (row.damageDealt != plane.damage or row.pops != plane.pops) {
                std.log.err("plane {d} damage/pops simulated {d}/{d}, observed {d}/{d}", .{ row.id, plane.damage, plane.pops, row.damageDealt, row.pops });
                return error.PlaneStatsMismatch;
            }
            report.planeStates += 1;
            planes += 1;
        }
        for (m.abilities.children.items) |c| {
            if (c.pending or c.spec.orbit == null) continue;
            const orb = c.phoenix orelse return error.MissingOrbit;
            var found = false;
            for (observed) |row| {
                if (ids.get(row.id) != orb.key(c.owner)) continue;
                if (found) return error.DuplicateEntityId;
                if (ids.get(row.parent) != c.owner or !std.mem.eql(u8, row.model, orb.model_name)) return error.OrbitOwnerMismatch;
                if (row.x != orb.pos.x or row.y != orb.pos.y) return error.OrbitPositionMismatch;
                if (row.damageDealt != orb.damage or row.pops != orb.pops) return error.OrbitStatsMismatch;
                found = true;
            }
            if (!found) return error.MissingOrbit;
        }
        var companions: usize = 0;
        for (0..Companion.slots(m)) |i| {
            const c = Companion.at(m, i) orelse continue;
            if (c.index != i) continue;
            for (observed) |row| {
                if (!std.mem.eql(u8, row.model, c.name) or ids.get(row.parent) != c.parent) continue;
                if (ids.get(row.id)) |key| {
                    if (key != c.key) continue;
                } else {
                    if (s.retired.contains(row.id)) return error.ReusedCompanion;
                    var existing = ids.valueIterator();
                    while (existing.next()) |bound| if (bound.* == c.key) return error.ReusedCompanion;
                    try ids.put(a, row.id, c.key);
                }
                if (row.x != c.pos.x or row.y != c.pos.y or row.damageDealt != c.damage or row.pops != c.pops) {
                    std.log.err("{s} simulated ({d},{d}) {d}/{d}, observed ({d},{d}) {d}/{d}", .{ c.name, c.pos.x, c.pos.y, c.damage, c.pops, row.x, row.y, row.damageDealt, row.pops });
                    return error.CompanionMismatch;
                }
                companions += 1;
                break;
            } else return error.MissingCompanion;
        }
        var pets: usize = 0;
        for (world.data.weapons[0..world.data.firing]) |*weapon| {
            const child = Leashed.get(m, weapon) orelse continue;
            try bindPet(a, ids, &s.retired, observed, child);
            pets += 1;
        }
        if (units.len == 0 and observed.len == 0 and world.wards.items.len == 0 and !s.had_children) return;
        const seen = try s.scratch.allocator().alloc(bool, world.wards.items.len);
        @memset(seen, false);
        const matched = try s.scratch.allocator().alloc(bool, units.len);
        @memset(matched, false);
        for (observed) |child| {
            if (std.mem.eql(u8, child.model, wards.Ward.name)) {
                const parent = ids.get(child.parent) orelse return error.UnknownWardParent;
                if (s.retired.contains(child.id)) return error.ReusedWardId;
                const bound = ids.get(child.id);
                for (world.wards.items, 0..) |unit, i| {
                    if (unit.owner != parent or unit.pos.x != child.x or unit.pos.y != child.y) continue;
                    if (bound) |id| {
                        if (unit.key != id) continue;
                    } else {
                        if (unit.end -| unit.spec.duration != world.clock) continue;
                        try ids.put(a, child.id, unit.key);
                    }
                    if (seen[i]) return error.DuplicateEntityId;
                    if (child.damageDealt != 0 or child.pops != 0) return error.WardStatsMismatch;
                    seen[i] = true;
                    break;
                } else return error.WardMismatch;
                continue;
            }
            if (ids.get(child.id)) |key| if (key >= Companion.base) {
                if (companions == 0) return error.CompanionCountMismatch;
                companions -= 1;
                continue;
            };
            if (ids.get(child.id)) |key| if (key >= carrier.Plane.base) {
                if (planes == 0) return error.PlaneCountMismatch;
                planes -= 1;
                continue;
            };
            for (Leashed.names) |name| {
                if (std.mem.eql(u8, name, child.model)) {
                    if (pets == 0) return error.PetCountMismatch;
                    pets -= 1;
                    break;
                }
            }
            if (!std.mem.startsWith(u8, child.model, "Sentry") and !std.mem.eql(u8, child.model, "SunAvatarMini") and !std.mem.eql(u8, child.model, "TrueSunAvatarMini")) continue;
            const parent = ids.get(child.parent) orelse return error.UnknownSentryParent;
            const bound = ids.get(child.id);
            if (s.retired.contains(child.id)) return error.ReusedSentryId;
            var found: ?usize = null;
            for (units, 0..) |unit, i| {
                if (bound) |id| if (id != sentry.key(unit.id)) continue;
                if (world.data.weapons[unit.slot].owner != parent) continue;
                const name = world.attack(unit.spawner).value(.sentries)[unit.choice].name;
                if (name.len == 0) return error.MissingSentryModel;
                if (!std.mem.eql(u8, name, child.model) or child.x != unit.pos.x or child.y != unit.pos.y) continue;
                if (found != null) return error.AmbiguousSentry;
                found = i;
            }
            const i = found orelse {
                std.log.err("unmatched {s} {d} under {d} at ({d}, {d})", .{ child.model, child.id, child.parent, child.x, child.y });
                return error.SentryMismatch;
            };
            if (matched[i]) return error.DuplicateEntityId;
            matched[i] = true;
            const unit = units[i];
            if (bound == null) {
                if (unit.expires -| world.attack(unit.spawner).value(.sentries)[unit.choice].lifespan != world.tick) return error.SentryBirthMismatch;
                try ids.put(a, child.id, sentry.key(unit.id));
                report.sentrySpawns += 1;
            }
            if (unit.damage != child.damageDealt or unit.pops != child.pops) {
                std.log.err("sentry {d} damage/pops: simulated {d}/{d}, observed {d}/{d}", .{ child.id, unit.damage, unit.pops, child.damageDealt, child.pops });
                return error.SentryStatsMismatch;
            }
            report.sentryStates += 1;
        }
        for (units, matched) |unit, ok| {
            const name = world.attack(unit.spawner).value(.sentries)[unit.choice].name;
            if (!ok and (std.mem.startsWith(u8, name, "Sentry") or std.mem.eql(u8, name, "SunAvatarMini") or std.mem.eql(u8, name, "TrueSunAvatarMini"))) return error.SentryCountMismatch;
        }
        for (seen) |ok| if (!ok) return error.WardCountMismatch;
        if (companions != 0) return error.CompanionCountMismatch;
        if (planes != 0) return error.PlaneCountMismatch;
        var it = ids.iterator();
        while (it.next()) |entry| {
            const key = entry.value_ptr.*;
            // CheckTCBOO destroys both partners during the round. Their
            // in-flight projectiles keep their original identity.
            if (key < sentry.key(0) and (key <= 0 or key >= m.next_id or m.tower(key) != null)) continue;
            if (key >= Companion.base) {
                if (Companion.find(m, key) != null) continue;
            } else if (key >= wards.Ward.base) {
                if (wards.find(world, key) != null) continue;
            } else if (key >= carrier.Plane.base) {
                if (carrier.find(world, key) != null) continue;
            } else if (key >= Leashed.base and Leashed.find(m, key) != null) continue;
            for (units) |unit| {
                if (sentry.key(unit.id) == key) break;
            } else {
                const raw = entry.key_ptr.*;
                try s.retired.put(std.heap.smp_allocator, raw, key);
                _ = ids.remove(raw);
            }
        }
        s.had_children = units.len > 0 or observed.len > 0;
    }

    fn fireOwner(m: *const Match, ids: *const Ids, retired: *const Ids, e: Event) !i64 {
        const raw = e.tower orelse return error.MissingFireOwner;
        const owner = ids.get(raw) orelse blk: {
            const id = retired.get(raw) orelse return error.UnknownFireOwner;
            for (m.pending_sacrifices.items) |t| if (t.id == id) break :blk id;
            return error.UnknownFireOwner;
        };
        if (owner >= Companion.base) {
            const c = Companion.find(m, owner) orelse return error.UnknownFireOwner;
            if (ids.get(e.parent orelse return error.MissingFireOwner) != c.parent) return error.CompanionParentMismatch;
        } else if (owner >= carrier.Plane.base) {
            const parent = ids.get(e.parent orelse return error.MissingPlaneParent) orelse return error.UnknownPlaneParent;
            const w = if (m.world) |*w| w else return error.MissingWorld;
            const i = carrier.find(w, owner) orelse return error.UnknownFireOwner;
            if (w.data.weapons[i].owner != parent) return error.PlaneParentMismatch;
        } else if (owner >= Leashed.base) {
            const parent = ids.get(e.parent orelse return error.MissingPetParent) orelse return error.UnknownPetParent;
            const child = Leashed.find(m, owner) orelse return error.UnknownFireOwner;
            if (child.weapon.owner != parent) return error.PetParentMismatch;
        } else if (owner >= sentry.key(0)) {
            const parent = ids.get(e.parent orelse return error.MissingSentryParent) orelse return error.UnknownSentryParent;
            const w = if (m.world) |*w| w else return error.MissingWorld;
            for (w.sentries.items) |unit| {
                if (sentry.key(unit.id) == owner and w.data.weapons[unit.slot].owner == parent) return owner;
            }
            return error.SentryParentMismatch;
        } else if (owner >= Phoenix.summon_base) {
            const parent = ids.get(e.parent orelse return error.MissingPhoenixParent) orelse return error.UnknownPhoenixParent;
            const child = Phoenix.find(m, owner) orelse return error.UnknownFireOwner;
            if (child.owner != parent) return error.PhoenixParentMismatch;
        }
        return owner;
    }

    pub fn check(s: *Stream, a: Allocator, m: *Match, ids: *Ids, hook: ?Hook) !Report {
        if (!s.symbols.bound) {
            const table = if (s.evidence_cache) |*entry| if (entry.hit) |*hit| hit.decoder.strings else &.{} else &.{};
            try s.symbols.bind(m.data(), table, s.level != .standard);
        }
        s.bloons.clear();
        s.shots.clear();
        // Spikes and traps can survive a round boundary. Their source
        // may have been sacrificed since the last sampled frame.
        if (!s.continuity) s.sentry_shots.current.clearRetainingCapacity();
        var result = Report{ .round = m.number };
        errdefer std.log.err("round {d}, frame {d}, evidence line {d}, tick {d}", .{ result.round, result.ticks, s.line, m.tick });
        var start = try s.next() orelse return error.MissingRound;
        while (s.level == .standard and !s.continuity and s.expected_hash == null and start.round < result.round and result.round == m.data().start) start = try s.next() orelse return error.MissingRound;
        if (start.kind != .start or start.round != result.round or start.tick < m.tick) return error.InvalidRoundStart;
        try m.advance(start.tick - m.tick, false);
        try m.start();
        if (hook) |h| try h.at(h.ctx, m.tick);
        while (try s.next()) |e| {
            if (e.round != result.round or !m.active) return error.TruncatedRound;
            if (e.kind == .fire) {
                if (e.tick != m.tick + 1) return error.FireTickMismatch;
                const timed = e.lastEmission != null;
                if (timed != (e.animationStartedAt != null) or
                    (s.pending.items.len != 0 and timed != s.clocks)) return error.PartialFireClockEvidence;
                s.clocks = timed;
                if (s.level != .standard) {
                    if (!timed) return error.MissingFireClocks;
                    const name = e.name orelse return error.MissingWeaponName;
                    const cached = if (s.evidence_cache) |*entry| entry.hit != null else false;
                    try s.names.append(std.heap.smp_allocator, if (cached) try s.symbols.observed(s.evidence_cache.?.frame.name.?) else try s.symbols.intern(name));
                }
                const owner = if (s.level == .internal) try fireOwner(m, ids, &s.retired, e) else 0;
                if (s.level == .internal and !ids.contains(e.tower.?)) {
                    try s.sentry_shots.addVolley(@intCast(e.tower.?), s.pending.items.len);
                }
                try s.pending.append(std.heap.smp_allocator, .{
                    .owner = owner,
                    .rate = e.RateFrames orelse return error.MissingRate,
                    .offset = e.animationOffsetFrames orelse return error.MissingOffset,
                    .last = e.lastEmission orelse 0,
                    .started = e.animationStartedAt orelse -1,
                });
                if (timed) result.weaponClocks += 1;
                result.weaponFires += 1;
                continue;
            }
            defer s.sentry_shots.clearVolleys();
            result.ticks += 1;
            const view = try s.tick(m, e, &result);
            const spawns = result.sentrySpawns;
            const states = result.sentryStates;
            try s.children(a, m, ids, e, &result);
            if (s.audit) |audit| {
                audit.checkedTicks += 1;
                audit.sentrySpawns += result.sentrySpawns - spawns;
                audit.sentryStates += result.sentryStates - states;
            }
            switch (e.kind) {
                .end, .victory, .defeat => {
                    if (m.active or (m.phase == .defeat) != (e.kind == .defeat) or (e.kind == .victory and m.phase != .victory)) return error.EndMismatch;
                    return result;
                },
                .frame => {
                    if (!m.active or e.frame != view.frame) return error.FrameMismatch;
                    rows(s, m, ids, view, e, &result) catch |err| {
                        const audit = s.audit orelse return err;
                        switch (err) {
                            error.EntityMismatch, error.EntityCountMismatch => audit.mismatch(e.tick),
                            else => return err,
                        }
                        // A failed match provides no trustworthy identity
                        // relation. Restart histories at the next sample.
                        s.bloons.clear();
                        s.shots.clear();
                        s.sentry_shots.current.clearRetainingCapacity();
                    };
                    result.sampledFrames += 1;
                    result.bloonStates += view.bloon_count;
                    if (hook) |h| try h.at(h.ctx, m.tick);
                },
                else => return error.UnexpectedEvent,
            }
        }
        return error.TruncatedRound;
    }

    pub fn finish(s: *Stream, m: *const Match) !void {
        const last = s.last_round;
        if (try s.next()) |e| {
            if (e.round > last) {
                if (s.level == .standard and !s.continuity and s.expected_hash == null) return;
                return error.ExtraEvidence;
            }
            if (e.kind != .victory or m.phase != .victory or e.tick != m.tick or try s.next() != null) return error.ExtraEvidence;
        }
    }
};

test "frame binding includes the actual final delimiter" {
    const input = "{\"kind\":\"start\",\"round\":1,\"tick\":0}";
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(input ++ "\n", &hash, .{});
    const hex = std.fmt.bytesToHex(hash, .lower);
    inline for (.{ input, input ++ "\n" }, 0..) |bytes, i| {
        var reader = Io.Reader.fixed(bytes);
        var stream = Stream{ .reader = &reader, .expected_hash = &hex };
        defer stream.deinit();
        try std.testing.expect((try stream.next()).?.kind == .start);
        try std.testing.expect(try stream.next() == null);
        if (i == 0) try std.testing.expectError(error.FrameDigestMismatch, stream.verifyHash()) else try stream.verifyHash();
    }
}

test "unordered standard rows preserve multiplicity with reused scratch" {
    const Row = struct { id: u32, history: u32 = 0, hp: u32, x: f32 = 0, y: f32 = 0 };
    var h: History = .{};
    defer h.deinit();
    const a = Row{ .id = 0, .hp = 1 };
    const b = Row{ .id = 0, .hp = 2 };
    var left = [_]Row{ a, a, b };
    var right = [_]Row{ b, a, a };
    try compareRows(Row, "test", &left, &right, &h, null);
    right[1] = b;
    const order = struct {
        fn equal(x: Row, y: Row) bool {
            return x.hp == y.hp;
        }
    };
    try std.testing.expect(!try h.match(Row, &left, &right, order, null, false));
}

test "identical actors can split in either order while keeping continuous histories" {
    const Row = struct { id: u32, history: u32 = 0, hp: u32, x: f32 = 0, y: f32 = 0 };
    var h: History = .{};
    defer h.deinit();
    var continued: u64 = 0;
    var left = [_]Row{ .{ .id = 1, .hp = 5 }, .{ .id = 2, .hp = 5 } };
    var right = [_]Row{ .{ .id = 88, .hp = 5 }, .{ .id = 77, .hp = 5 } };
    try compareRows(Row, "test", &left, &right, &h, &continued);
    try std.testing.expectEqual(h.observed.get(77), h.observed.get(88));
    try std.testing.expectEqual(0, continued);
    for (&left) |*x| x.hp = if (x.id == 1) 3 else 4;
    for (&right) |*x| x.hp = if (x.id == 77) 3 else 4;
    try compareRows(Row, "test", &left, &right, &h, &continued);
    try std.testing.expectEqual(2, continued);
    try std.testing.expectEqual(h.simulated.get(1), h.observed.get(77));
    try std.testing.expect(h.simulated.get(1) != h.observed.get(88));
    right[1].id = right[0].id;
    h.clear();
    try std.testing.expectError(error.DuplicateEntityId, compareRows(Row, "test", &left, &right, &h, &continued));
}

test "pet binding distinguishes handlers and preserves child identity" {
    const a = std.testing.allocator;
    var ids: Ids = .empty;
    defer ids.deinit(a);
    var retired: Ids = .empty;
    defer retired.deinit(a);
    try ids.put(a, 10, 1);
    try ids.put(a, 11, 2);
    const pet = @import("../towers/handler.zig").Pet{ .pos = .{ .x = 8, .y = 4 }, .height = 0, .damage = 12 };
    const weapon = @import("../catalog/model.zig").Weapon{ .owner = 1, .attack = 0, .pos = pet.pos, .mode = .First, .income = 1, .ready = 0 };
    const child = Leashed{ .key = Leashed.base + 3, .path = 0, .name = "Piranha", .weapon = &weapon, .pet = &pet };
    const row = Child{ .id = 100, .parent = 10, .model = "Piranha", .x = 8, .y = 4, .damageDealt = 12, .pops = 0 };
    var other = row;
    other.parent = 11;
    other.id = 101;
    try std.testing.expectError(error.MissingPet, bindPet(a, &ids, &retired, &.{other}, child));
    try bindPet(a, &ids, &retired, &.{ other, row }, child);
    try bindPet(a, &ids, &retired, &.{row}, child);
    try std.testing.expectEqual(child.key, ids.get(row.id).?);
    other.parent = 10;
    try std.testing.expectError(error.AmbiguousPet, bindPet(a, &ids, &retired, &.{ row, other }, child));
    try std.testing.expectError(error.PetIdentityMismatch, bindPet(a, &ids, &retired, &.{other}, child));
    try retired.put(a, other.id, child.key);
    try std.testing.expectError(error.ReusedPetId, bindPet(a, &ids, &retired, &.{other}, child));
}

test "raw and cached streams reject the same out-of-order event and wrong report hash" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(io, &buf)];
    const first = "{\"kind\":\"start\",\"round\":3,\"tick\":10}\n";
    const second = "{\"kind\":\"frame\",\"round\":3,\"tick\":9}\n";
    const bytes = first ++ second;
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
    const hex = std.fmt.bytesToHex(hash, .lower);
    try tmp.dir.writeFile(io, .{ .sub_path = "frames", .data = bytes });
    const file = try tmp.dir.openFile(io, "frames", .{});
    defer file.close(io);
    // Build a deliberately invalid timeline at the codec boundary.
    {
        var entry = try cache.Cache.open(a, io, file, dir, &hex);
        defer entry.deinit();
        entry.append(try json.parse(a, first));
        entry.append(try json.parse(a, second));
        try entry.finish(hash);
    }
    for ([_]bool{ false, true }) |cached| {
        var reader = Io.Reader.fixed(bytes);
        var s = Stream{ .reader = &reader, .expected_hash = &hex };
        defer s.deinit();
        if (cached) {
            s.evidence_cache = try cache.Cache.open(a, io, file, dir, &hex);
            try std.testing.expect(s.evidence_cache.?.hit != null);
        }
        try std.testing.expectEqual(json.Kind.start, (try s.next()).?.kind);
        try std.testing.expectError(error.OutOfOrderEvidence, s.next());
        try std.testing.expectEqual(2, s.line);
        var bad_reader = Io.Reader.fixed(first);
        var bad = Stream{ .reader = &bad_reader, .expected_hash = "wrong" };
        defer bad.deinit();
        if (cached) {
            bad.evidence_cache = try cache.Cache.open(a, io, file, dir, "wrong");
            try std.testing.expect(bad.evidence_cache.?.hit == null);
        }
        _ = try bad.next();
        try std.testing.expect(try bad.next() == null);
        try std.testing.expectError(error.FrameDigestMismatch, bad.verifyHash());
    }
}
