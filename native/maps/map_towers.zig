//! Local CreateTowerAction state and the two content-specific triggers.
const std = @import("std");
const sim = @import("../sim/match.zig");
const Match = sim.Match;
const track = @import("../core/track.zig");
const Vec = track.Vec;
const actor = @import("map_actor.zig");
const none = @import("../catalog/model.zig").none;
const World = @import("../sim/world.zig").World;

pub const Chip = struct { position: [2]f32, radius: f32, required: u32 };
pub const Crypt = struct { graves: [4]u32, cells: [6]u32 };

pub const Spec = struct {
    shop: u32,
    position: [2]f32,
    reverse: [2]f32,
    delay: u32,
    angle: f32,
    blocked: bool,
    reach: f32,
    offsets: []const Vec = &.{},
    chip: ?Chip = null,
    crypt: ?Crypt = null,
    device: ?actor.Spec = null,

    pub fn validate(q: *const Spec, d: *const @import("../catalog/catalog.zig").Definition) !void {
        if (q.shop >= d.shop.len or d.shop[q.shop].available or d.shop[q.shop].category != 64 or q.delay > 100000 or q.offsets.len > 4096) return error.InvalidMapTower;
        if (q.chip) |c| if (c.required == 0 or c.radius <= 0 or q.offsets.len == 0) return error.InvalidMapChip;
        if (q.crypt) |g| {
            for (g.graves) |i| if (i >= d.maps.regions.len) return error.InvalidGrave;
            for (g.cells) |i| if (i >= d.maps.regions.len) return error.InvalidGrave;
        }
        if (q.device) |*s| try s.validate(d.setup.attacks.len);
    }
};

fn shuffle(rng: *@import("../core/random.zig").Stream, list: []Vec) void {
    var end: u32 = @intCast(list.len);
    while (end > 1) {
        const i = rng.between(0, end);
        end -= 1;
        std.mem.swap(Vec, &list[i], &list[end]);
    }
}

// CheckPositions (1249cd0) partitions candidates before shuffling both
// lists. Preserve the RNG draws even if an unblocked location is available.
fn destination(m: *Match, q: *const Spec) Vec {
    const d = m.data();
    const point = if (std.mem.eql(u8, d.mode, "Reverse")) q.reverse else q.position;
    const origin = Vec{ .x = point[0], .y = point[1] };
    if (q.offsets.len == 0) return origin;
    var available: [4096]Vec = undefined;
    var occupied: [4096]Vec = undefined;
    var n: usize = 0;
    var blocked: usize = 0;
    const item = d.shop[q.shop];
    for (q.offsets) |offset| {
        const pos = origin.add(offset);
        if (@abs(pos.x) > 150 or @abs(pos.y) > 116) continue;
        var segments = @import("../towers/supply.zig").Segments{ .paths = d.setup.paths, .caches = m.catalog.caches, .origin = pos, .reach = q.reach };
        if (q.reach != 0 and segments.next() == null) continue;
        if (m.location(q.shop, pos, -1) != null) {
            available[n] = pos;
            n += 1;
        } else if (@import("placement.zig").location(d.setup.terrain.areas, d.surfaces, q.shop, item.shape, item.sites, pos, .{}) != null) {
            occupied[blocked] = pos;
            blocked += 1;
        }
    }
    shuffle(&m.rng, available[0..n]);
    shuffle(&m.rng, occupied[0..blocked]);
    if (n > 0) return available[0];
    if (blocked > 0) return occupied[0];
    return origin;
}

pub const State = struct {
    due: u32 = none,
    placed: bool = false,
    position: Vec = .{},
    hits: u32 = 0,
    chip: ?Chip = null,
    pending: bool = false,
    graves: u8 = 0,
    device: ?actor.State = null,

    pub fn queue(s: *State, m: *Match) void {
        if (s.placed or s.due != none) return;
        const q = if (m.data().maps.power) |*q| q else return;
        s.position = destination(m, q);
        s.due = m.tick +| q.delay;
        m.dirty = true;
    }

    // CreateTowerActionSimBehavior.PerformAction (124ac50) clones
    // the footprint while the release animation is pending. The clone
    // is excluded from selection and has no combat behaviors.
    pub fn reserves(s: *const State, m: *const Match, shape: @import("placement.zig").Shape, pos: Vec) bool {
        const d = m.data();
        const item = d.shop[d.maps.power.?.shop].shape;
        return !item.nonblocking and shape.overlaps(pos, item, s.position);
    }

    pub fn dispatch(s: *State, m: *Match) !void {
        const q = if (m.catalog.data.maps.power) |*q| q else return;
        const pos = s.position;
        // SpawnTower (124b270) removes the placeholder before querying
        // the released tower's surface.
        const due = s.due;
        s.due = none;
        errdefer s.due = due;
        const location = m.location(q.shop, pos, -1) orelse @import("placement.zig").Location{ .height = m.data().setup.terrain.elevation(pos) };
        try m.placePower(q.shop, pos, location);
        const tower = &m.towers.items[m.towers.items.len - 1];
        tower.sellable = !m.data().no_sell and !q.blocked;
        if (q.device) |*spec| s.device = .{ .spec = spec, .owner = tower.id, .angle = q.angle };
        s.placed = true;
    }

    // MapItemVsProjectileBehavior.FilterProjectile (1252370) only accepts
    // the matching chip-tagged child projectile, never the enclosing shell.
    pub fn hit(s: *State, w: *World, p: *const @import("../combat/projectile.zig").Shot) void {
        const q = s.chip orelse return;
        if (s.hits >= q.required) return;
        const distance = p.pos.sub(.{ .x = q.position[0], .y = q.position[1] }).len2();
        const reach = q.radius + p.radius;
        if (distance > reach * reach) return;
        s.hits += 1;
        if (s.hits == q.required) {
            s.pending = true;
            w.rebind = true;
        }
    }

    pub fn deliver(s: *State, m: *Match) void {
        s.pending = false;
        @import("map_events.zig").notify(m, .{ .kind = .chip, .number = m.number });
    }
};

// EncryptedTrigger.CheckStep1 / OnTowerSacrificed / OnTempleCreated
// (12bc5f0 / 12bd1c0 / 12bcfc0). The outer grave class test is independent
// from the tier-five sacrifice positions in the four inner cells.
pub fn temple(m: *Match, tower: *const sim.Tower, consumed: []const i64) !void {
    const d = m.data();
    const q = d.maps.power orelse return;
    const crypt = q.crypt orelse return;
    const state = &m.maps.power;
    if (state.placed or !std.mem.eql(u8, d.shop[tower.shop].name, "SuperMonkey")) return;
    const regions = d.maps.regions;
    var flags: u8 = 0;
    for (m.towers.items) |*t| {
        const category = d.shop[t.shop].category;
        for (crypt.graves, 0..) |i, bit| {
            const mask = @as(u8, 1) << @intCast(bit);
            if (category & mask != 0 and regions[i].area.inside(t.pos)) flags |= mask;
        }
    }
    if (flags == 15) for (consumed) |id| {
        const sacrifice = m.tower(id) orelse continue;
        if (sacrifice.tier() < 5) continue;
        for (crypt.cells[0..5], 0..) |i, bit| if (regions[i].area.inside(sacrifice.pos)) {
            state.graves |= @as(u8, 1) << @intCast(if (bit == 4) 1 else bit);
        };
    };
    if (state.graves != 15 or tower.tiers[0] != 4 or !regions[crypt.cells[5]].area.inside(tower.pos)) return;
    const id = tower.id;
    @import("map_events.zig").notify(m, .{ .kind = .crypt, .number = m.number });
    m.remove(id, true);
    if (state.due <= m.tick) try state.dispatch(m);
}
