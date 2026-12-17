//! Borrowed, fixed-capacity diagnostics for a selected tick window. Never store
//! entity references here. Damage and publication can relocate both arrays.
const std = @import("std");

pub const Kind = enum { shuffle, aim, collision, candidate, resolved, travel, emitted, queued, published, spawn, split, movement, search, consider, acquired, steer };
pub const Rejection = enum { dead, invulnerable, distance, delay, history, tracking, bound, camo, filter, pierce, carry, capture, cone, target, sight, chance };

pub const Event = struct {
    kind: Kind,
    tick: u32 = 0,
    age: ?u32 = null,
    search_at: ?u32 = null,
    range: ?f32 = null,
    distance2: ?f32 = null,
    draws: u64 = 0,
    shot: ?u32 = null,
    owner: ?i64 = null,
    process: ?usize = null,
    factory: ?u32 = null,
    target: ?u32 = null,
    history: ?usize = null,
    pierce: ?f32 = null,
    bloon: ?u32 = null,
    layer: ?u32 = null,
    hp: ?u32 = null,
    bucket: ?usize = null,
    rejected: ?Rejection = null,
    x: ?f32 = null,
    y: ?f32 = null,
};

pub const Boundary = struct { decision: usize, tick: u32, draws: u64, synced: i32 };

pub const Buffer = struct {
    boundaries: [256]Boundary = undefined,
    used: usize = 0,
    tick: u32,
    last: u32,
    current: u32 = 0,
    shot: ?u32 = null,
    rows: []Event,
    count: usize = 0,
    dropped: usize = 0,

    pub fn boundary(buf: *Buffer, decision: usize, tick: u32, rng: *const @import("../core/random.zig").Stream) void {
        if (buf.used == buf.boundaries.len) {
            buf.dropped += 1;
            return;
        }
        buf.boundaries[buf.used] = .{ .decision = decision, .tick = tick, .draws = rng.draws, .synced = rng.pending };
        buf.used += 1;
    }

    pub fn init(alloc: std.mem.Allocator, spec: []const u8) !Buffer {
        var parts = std.mem.splitScalar(u8, spec, ':');
        const first = try std.fmt.parseInt(u31, parts.next().?, 10);
        const last = if (parts.next()) |s| try std.fmt.parseInt(u31, s, 10) else first;
        const shot = if (parts.next()) |s| try std.fmt.parseInt(u32, s, 10) else null;
        if (last < first or parts.next() != null) return error.InvalidWindow;
        return .{ .tick = first, .last = last, .shot = shot, .rows = try alloc.alloc(Event, 4096) };
    }

    pub fn select(buf: *Buffer, tick: u32) ?*Buffer {
        buf.current = tick;
        return if (tick >= buf.tick and tick <= buf.last) buf else null;
    }

    pub fn record(buf: *Buffer, event: Event) void {
        if (buf.shot != null and buf.shot != event.shot) return;
        if (buf.count == buf.rows.len) {
            buf.dropped += 1;
            return;
        }
        buf.rows[buf.count] = event;
        buf.rows[buf.count].tick = buf.current;
        buf.count += 1;
    }
};
