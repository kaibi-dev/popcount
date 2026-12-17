//! Silas's sustained slow, repeated freezes and shard aiming.
const std = @import("std");
const model = @import("../catalog/model.zig");
const projectiles = @import("../combat/projectile.zig");
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const Vec = @import("../core/track.zig").Vec;

pub const Rime = struct {
    slow: u32,
    freeze: u32,
    burst: u32,

    // SilasApplyRime.Collide (10020b0). The first hit marks, the second
    // freezes, and each hit on an already frozen mark creates a blast.
    pub fn hit(q: Rime, w: *World, shot: *projectiles.Shot, b: *Bloon) !void {
        const status = @import("../bloons/status.zig");
        const name = w.data.effects[q.slow].name;
        if (status.has(b, w, name)) {
            if (b.frozen) {
                const order = projectiles.Emission{
                    .attack = q.burst,
                    .weapon = shot.weapon,
                    .pos = b.pos,
                    .height = b.height(w),
                };
                try order.release(w);
            }
            try status.attach(w, b, q.freeze, shot.weapon, 0);
        }
        try status.attach(w, b, q.slow, shot.weapon, 0);
    }
};

pub const Tracking = struct {
    minimum: f32,
    acceleration: f32,
    delay: u32,

    // EmitFromSharedTowers.Emit (f2ef30) compares the target distance
    // against the caster first. Ties keep the earlier emitter.
    pub fn origin(w: *const World, caster: Vec, target: Vec, mask: u64) ?model.Provider {
        var best = target.sub(caster).len2();
        var result: ?model.Provider = null;
        for (w.data.providers) |t| {
            if (t.base & mask == 0) continue;
            const d = target.sub(t.pos).len2();
            if (d >= best) continue;
            best = d;
            result = t;
        }
        return result;
    }

    // SilasTrackTarget.Process and UpdateVelocity (1003150, 10039f0).
    pub fn advance(q: Tracking, w: *World, p: *projectiles.Shot, a: *const model.Attack) void {
        if (p.elapsed <= q.delay + 1) return;
        p.step = @min(a.step, p.step + q.acceleration);
        if (w.indexOf(p.target)) |index| {
            const b = &w.bloons.items[index];
            const point = b.pos.add(p.motion.offset);
            if (p.allows(w, b, a) and (a.ignore_blockers or w.data.terrain.clear(p.pos, p.height, point))) {
                const diff = point.sub(p.pos);
                if (diff.len2() > 0) p.dir = diff.scaled(1 / @sqrt(diff.len2()));
            } else p.target = 0;
        }
        p.pos = p.pos.add(p.dir.scaled(p.step));
    }
};

const Match = @import("../sim/match.zig").Match;
const Tower = @import("../sim/match.zig").Tower;

pub const Winter = struct {
    ice: u32,
    duration: f32 = 0,
    discount: f32 = 0,
    extra: bool = false,
    xp: ?struct { towers: u64, tier: u32, rate: f32, cap: f32 } = null,
    fragments: []const Fragments = &.{},

    pub fn refresh(s: Winter, m: *Match, source: *Tower) void {
        var count: f32 = 0;
        for (m.towers.items) |*t| {
            if (s.xp) |q| if (t.tier() >= q.tier and @import("grants.zig").included(q.towers, t)) {
                count += 1;
            };
            if (t == source) continue;
            t.freeze_scale = @max(t.freeze_scale, 1 + s.duration);
            if (t.shop == s.ice and s.fragments.len > 0 and t.pos.sub(source.pos).len2() <= source.range * source.range)
                t.fragments = s.fragments;
        }
        if (s.xp) |q| source.round_xp = 1 + @min(q.cap, q.rate * count);
    }
};

pub const Fragments = struct {
    attack: u32,
    levels: u32,
    minimum: f32,
    acceleration: f32,
    rings: [3]struct { limit: u32, tier: u32, speed: f32, radius: f32 },

    pub fn valid(q: Fragments, count: usize) bool {
        if (q.attack >= count or q.levels > 3 or q.minimum <= 0 or q.acceleration < 0) return false;
        for (q.rings) |ring| if (ring.limit == 0 or ring.limit > 16 or ring.radius <= 0) return false;
        return true;
    }
    // OnProjectilesCreated (10bff90) fills one vacancy per volley,
    // starting with the innermost tier-eligible ring.
    pub fn create(q: *const Fragments, w: *World, slot: u32) !void {
        const owner = &w.data.weapons[slot];
        var occupied: u64 = 0;
        for (w.shots.items) |shot| {
            const key = shot.motion.shard orelse continue;
            if (w.data.weapons[shot.weapon].owner == owner.owner)
                occupied |= @as(u64, 1) << key;
        }
        for (q.rings[0..q.levels], 0..) |ring, level| {
            if (ring.tier > owner.fragment_tier) continue;
            for (0..ring.limit) |index| {
                const key: u6 = @intCast(level * 16 + index);
                if (occupied & (@as(u64, 1) << key) != 0) continue;
                const a = w.attack(q.attack);
                try w.addShot(.{
                    .id = w.next_shot,
                    .attack = q.attack,
                    .weapon = slot,
                    .pos = owner.pos,
                    .origin = owner.pos,
                    .dir = .{ .y = 1 },
                    .height = owner.height,
                    .pierce = a.pierce,
                    .step = q.minimum,
                    .ttl = a.lifetime,
                    .radius = a.radius,
                    .motion = .{ .shard = key },
                    .inherit_camo = owner.detects,
                });
                w.next_shot += 1;
                return;
            }
        }
    }
};

pub fn orbit(w: *World, p: *projectiles.Shot, key: u6) void {
    const source = &w.data.weapons[p.weapon];
    if (source.sold or source.fragments.len == 0 or key >= 48) {
        p.pierce = 0;
        return;
    }
    const q = &source.fragments[0];
    const ring = q.rings[key / 16];
    const elapsed: f32 = @floatFromInt(w.clock -| source.fragment_start);
    const angle = @mod(elapsed * ring.speed, 360) + @as(f32, @floatFromInt(key % 16)) * 360 / @as(f32, @floatFromInt(ring.limit));
    const target = source.pos.add(Vec.forward(angle).scaled(ring.radius));
    const delta = target.sub(p.pos);
    if (delta.len2() > 0) p.dir = delta.scaled(1 / @sqrt(delta.len2()));
    p.step = @min(w.attack(p.attack).step, p.step + q.acceleration);
    p.pos = p.pos.add(p.dir.scaled(p.step));
}

// DetonateEffect.Collide (fdec30) consumes the remaining freeze duration.
pub fn detonate(world: *World, b: *Bloon, damage: f32) !u32 {
    for (b.effects) |entry| {
        const spec = &world.data.effects[entry.spec];
        if (spec.kind != .FreezeModel) continue;
        const remaining: f32 = @floatFromInt(entry.expires -| b.elapsed);
        try @import("../bloons/status.zig").clear(world, b, &.{spec.name});
        return @intFromFloat(model.roundEven(damage * (remaining / 60)));
    }
    return 0;
}

pub const Cascade = struct {
    attack: u32,
    targets: u64,
    limit: u32,
    speed: f32,
};

pub const Burial = struct {
    attack: u32,
    spacing: u32,
    delay: u32,
    period: u32,
};

const Site = struct {
    distance: f32,
    tower: ?i64 = null,
    point: Vec = .{},
    height: f32 = 0,

    fn near(_: void, a: Site, b: Site) bool {
        return a.distance < b.distance;
    }
    fn far(_: void, a: Site, b: Site) bool {
        return a.distance > b.distance;
    }
};

pub const Wave = struct {
    sites: std.ArrayList(Site) = .empty,
    index: usize = 0,
    due: u32 = 0,
    start: u32 = 0,

    pub fn pending(self: *const Wave) bool {
        return self.index < self.sites.items.len;
    }

    pub fn clone(self: *const Wave, a: std.mem.Allocator) !Wave {
        if (!self.pending()) return .{};
        var result = self.*;
        result.sites = try self.sites.clone(a);
        return result;
    }

    // FrozenCascade.FindTowersToAffect and Activate (116c610, 1168d20)
    // yield Silas first. A stable distance sort precedes the target cap.
    pub fn cascade(self: *Wave, m: *Match, source: *const Tower, q: Cascade) !void {
        const a = m.storage.allocator();
        self.sites.clearRetainingCapacity();
        try self.sites.append(a, .{ .tower = source.id, .distance = 0 });
        for (m.data().shop, 0..) |base, i| {
            if (q.targets & (@as(u64, 1) << @intCast(i)) == 0) continue;
            const sky = std.mem.eql(u8, base.name, "Skywarden");
            for (m.towers.items) |*t| {
                if (t.shop != i or t.lifted or (sky and t.tiers[2] < 3)) continue;
                try self.sites.append(a, .{ .tower = t.id, .distance = t.pos.sub(source.pos).len2() });
            }
        }
        std.mem.sort(Site, self.sites.items, {}, Site.near);
        self.sites.shrinkRetainingCapacity(@min(self.sites.items.len, q.limit));
        self.start = m.tick;
        self.due = m.tick +| 1;
        self.index = 0;
    }

    // FrozenBurial.GeneratePositions (1167f40) takes every spacing % 7
    // segments. It selects the farthest first and emits from the back.
    pub fn burial(self: *Wave, m: *Match, source: *const Tower, q: Burial) !void {
        self.sites.clearRetainingCapacity();
        const stride: f32 = @floatFromInt(7 * @max(1, q.spacing % 7));
        for (m.data().setup.paths, m.catalog.caches) |path, cache| {
            var from: f32 = 0;
            while (from < path.length) : (from += stride) {
                const mid = (from + @min(from + 7, path.length)) * 0.5;
                if (path.effects.len != 0 and path.effect(mid).immune) continue;
                const pos = if (cache.count > 0) cache.sample(mid) else path.point(cache, mid);
                if (@abs(pos.x) > 150 or @abs(pos.y) > 116) continue;
                try self.sites.append(m.storage.allocator(), .{
                    .distance = @sqrt(pos.sub(source.pos).len2()),
                    .point = pos,
                    .height = cache.height(mid),
                });
            }
        }
        std.mem.sort(Site, self.sites.items, {}, Site.far);
        std.mem.reverse(Site, self.sites.items);
        self.due = m.tick +| q.delay +| 1;
        self.index = 0;
    }

    // The list order is fixed on cast. Process (1169350) rechecks the
    // distance to the current position, skipping sold or suspended towers.
    pub fn advance(self: *Wave, m: *Match, slot: *const @import("abilities/casting.zig").Slot, tick: u32) !void {
        const source = m.tower(slot.owner) orelse return error.MissingAbilityOwner;
        try m.ensureBound();
        const w = &m.world.?;
        const weapon = @import("abilities/casting.zig").primary(w.data.weapons[0..w.data.firing], source.id) orelse return error.MissingAbilityWeapon;
        while (self.pending()) {
            const site = self.sites.items[self.index];
            if (site.tower) |id| {
                const q = slot.effect(.cascade).?.cascade;
                if (m.tower(id)) |t| if (!t.lifted) {
                    const reach = @as(f32, @floatFromInt(tick - self.start)) * q.speed;
                    const d2 = t.pos.sub(source.pos).len2();
                    if (reach * reach < d2) {
                        const wait: u32 = @intFromFloat(@min(360000, @ceil(@sqrt(d2) / q.speed)));
                        self.due = @max(tick +| 1, self.start +| wait);
                        break;
                    }
                    try emit(w, weapon, q.attack, t.pos, t.terrain.height);
                };
                self.index += 1;
            } else {
                const q = slot.effect(.burial).?.burial;
                try emit(w, weapon, q.attack, site.point, site.height);
                self.index += 1;
                self.due = tick +| q.period +| 1;
                break;
            }
        }
        try w.flush();
        m.next_shot = w.next_shot;
        m.rng = w.rng;
    }
};

pub fn emit(w: *World, weapon: u32, attack: u32, point: Vec, height: f32) !void {
    const first = w.created.items.len;
    const shot = projectiles.Emission{ .weapon = weapon, .attack = attack, .pos = point, .height = height };
    try shot.release(w);
    if (w.attack(attack).arrival) |arrival| {
        for (w.created.items[first..]) |*p| arrival.initialize(p, point, height);
    }
}
