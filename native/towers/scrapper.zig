//! Bloonscrapper.Process and ScrapperBloonBehavior. The ordered queue holds
//! stable bloon IDs because hits can create descendants and reallocate storage.
const std = @import("std");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const track = @import("../core/track.zig");
const Vec = track.Vec;
const impact = @import("../combat/impact.zig");

pub const Capture = struct { ignore: u64, storage: bool, per_layer: u32, on_damage: bool };
pub const Scrap = struct {
    kill: f32,
    exclude: u64,
    threshold: f32,
    radius: f32,
    damage: f32,
    preload: f32,
};

const Held = struct {
    id: u32,
    started: ?u32 = null,
    hits: u32 = 0,
    damage: f32 = 0,
    elapsed: u32 = 0,
};

pub const Snapshot = struct {
    queue: []const Held,
    direction: Vec,
    scrap: f32,
    deposited: f32 = 0,
};

pub const Setup = struct {
    hit: u32,
    interval: u32,
    offset: [3]f32,
    speed: f32,
    capacity: u32,
    limit: u32,
    hits: u32,
    moab_limit: u32,
    blocks: bool,
    damage_cap: f32,
    displacement: f32,
    storage: bool,
    max_scrap: f32,
    decay: f32,
    deposit: f32 = 0,
    per_deposit: f32 = 0,
    conversion: f32,
    cash_multiplier: f32,
    round_end: bool,
    wind: struct { low: f32, high: f32, speed: f32, tags: u64, scale: f32 },
    initial: Snapshot,
    weapon: u32,
};

pub const State = struct {
    queue: std.ArrayList(Held) = .empty,
    direction: Vec,
    scrap: f32,
    deposited: f32 = 0,
    paused: bool = false,

    pub fn init(alloc: std.mem.Allocator, initial: Snapshot) !State {
        var s = State{ .direction = initial.direction, .scrap = initial.scrap, .deposited = initial.deposited };
        try s.queue.appendSlice(alloc, initial.queue);
        return s;
    }

    pub fn save(self: *const State) Snapshot {
        return .{ .queue = self.queue.items, .direction = self.direction, .scrap = self.scrap, .deposited = self.deposited };
    }

    fn slot(self: *State, id: u32) ?*Held {
        for (self.queue.items) |*item| if (item.id == id) return item;
        return null;
    }

    fn room(self: *const State, world: *const World, s: *const Setup, moab: bool) bool {
        if (s.storage) return self.scrap < s.max_scrap;
        if (self.queue.items.len >= s.capacity) return false;
        var count: u32 = 0;
        for (self.queue.items) |item| {
            const i = world.indexOf(item.id) orelse continue;
            count += @intFromBool(world.data.layers[world.bloons.items[i].layer].moab);
        }
        return (!moab or count < s.moab_limit) and !(s.blocks and count > 0);
    }

    pub fn attach(self: *State, world: *World, index: u32, enemy: *Bloon) !void {
        if (enemy.offTrack() or !self.room(world, &world.data.scrappers[index], world.data.layers[enemy.layer].moab)) return;
        try self.queue.append(world.alloc, .{ .id = enemy.id });
        enemy.held_by = index;
    }

    pub fn inherit(self: *State, world: *World, parent: u32, enemy: *Bloon) !void {
        const setup = &world.data.scrappers[enemy.held_by];
        const moab = world.data.layers[enemy.layer].moab;
        if (self.slot(parent)) |source| {
            if (source.hits < setup.hits and (!moab or source.damage < setup.damage_cap) and
                (setup.limit == 0 or source.elapsed < setup.limit) and self.room(world, setup, moab))
            {
                var copy = source.*;
                copy.id = enemy.id;
                try self.queue.append(world.alloc, copy);
                return;
            }
        }
        if (moab) {
            enemy.held_by = model.none;
            enemy.pos = world.data.paths[enemy.path].point(world.caches[enemy.path], enemy.distance);
        } else release(world, setup, enemy, 0);
    }

    fn suction(world: *const World, s: *const Setup) f32 {
        const air = world.data.weapons[s.weapon].air;
        if (air == model.none or world.aircraft[air].hover.charged == 0) return s.speed;
        const h = world.data.aircraft[air].hover orelse return s.speed;
        return s.speed * h.suction;
    }

    pub fn move(self: *State, world: *World, b: *Bloon) void {
        const s = &world.data.scrappers[b.held_by];
        const item = self.slot(b.id) orelse return;
        const w = world.data.weapons[s.weapon];
        const origin = if (w.air == model.none) w.pos else world.aircraft[w.air].pos;
        const offset = s.offset;
        const dir = if (w.air == model.none) self.direction else Vec.forward(world.aircraft[w.air].angle);
        const altitude = (if (w.air == model.none) w.height else 250) + offset[2];
        const pivot = Vec{
            .x = origin.x + (offset[1] * dir.x + offset[0] * dir.y),
            .y = origin.y + ((offset[1] * dir.y - offset[0] * dir.x) - offset[2] / track.camera),
        };
        if (item.started == null) {
            if (b.approach(world, pivot, altitude, suction(world, s), false)) item.started = world.tick;
        } else {
            b.pos.x = pivot.x + world.rng.single() * 3;
            b.pos.y = pivot.y + world.rng.single() * 3;
            b.altitude = altitude + world.rng.single() * 3;
            item.elapsed += 1;
        }
    }

    fn release(world: *World, s: *const Setup, b: *Bloon, elapsed: u32) void {
        b.held_by = model.none;
        if (b.hp == 0) return;
        const layer = world.data.layers[b.layer];
        const roll = world.rng.single();
        var distance: f32 = undefined;
        if (layer.moab) {
            const fraction = @as(f32, @floatFromInt(b.hp)) / @as(f32, @floatFromInt(layer.hp));
            const lost = @trunc((100 - fraction * 100) * 0.25);
            distance = -(layer.step * @as(f32, @floatFromInt(elapsed)) * ((1 - lost / 100) * s.displacement));
            b.wind_step = suction(world, s);
        } else {
            distance = s.wind.low + roll * (s.wind.high - s.wind.low);
            if (layer.tags & s.wind.tags != 0) distance *= s.wind.scale;
            b.wind_step = layer.step * s.wind.speed;
        }
        b.altitude = b.height(world);
        impact.move(world, b, layer.radius, distance);
    }

    pub fn advance(self: *State, world: *World, s: *const Setup) !void {
        const hit = world.attack(s.hit);
        // Bloonscrapper.UpdateProjectile (102d200) attaches a persistent
        // projectile. Process (102c820) collides it only with held bloons.
        const owner = world.data.weapons[s.weapon];
        const projectile = for (world.shots.items, 0..) |*shot, j| {
            if (shot.shred_hit and shot.weapon == s.weapon and shot.ttl != 0) {
                shot.pos = owner.pos;
                shot.height = owner.height;
                break j;
            }
        } else blk: {
            try world.addShot(.{
                .id = world.next_shot,
                .weapon = s.weapon,
                .attack = s.hit,
                .shred_hit = true,
                .pos = owner.pos,
                .origin = owner.pos,
                .height = owner.height,
                .dir = .{ .y = 1 },
                .pierce = hit.pierce,
                .step = 0,
                .radius = hit.radius,
                .ttl = 1,
            });
            world.next_shot += 1;
            break :blk world.shots.items.len - 1;
        };
        const air = owner.air;
        const boost = if (air == model.none) 0 else world.aircraft[air].hover.boost;
        const interval = @as(f32, @floatFromInt(s.interval)) / (1 + boost);
        var i: usize = 0;
        while (i < self.queue.items.len) {
            const slot_id = self.queue.items[i].id;
            const index = world.indexOf(slot_id) orelse {
                _ = self.queue.orderedRemove(i);
                continue;
            };
            const item = &self.queue.items[i];
            if (item.started == null or @as(f32, @floatFromInt(world.tick)) < @as(f32, @floatFromInt(item.started.?)) + interval) {
                i += 1;
                continue;
            }
            item.started = world.tick;
            item.hits += 1;
            const enemy = &world.bloons.items[index];
            const hp = enemy.hp;
            const moab = world.data.layers[enemy.layer].moab;
            const amount = hit.damageAgainst(enemy, world);
            world.shots.items[projectile].pierce -= 1;
            try @import("../combat/damage.zig").degrade(world, null, index, s.hit, s.weapon, amount, &.{});
            // Degradation may have grown both lists. Reacquire both addresses.
            const current = &world.bloons.items[index];
            const after = &self.queue.items[i];
            after.damage += @as(f32, @floatFromInt(@as(i64, hp) - current.hp));
            const done = if (moab) after.damage >= s.damage_cap else after.hits >= s.hits;
            if (current.hp == 0 or done or (s.limit > 0 and after.elapsed >= s.limit)) {
                release(world, s, current, after.elapsed);
                _ = self.queue.orderedRemove(i);
            } else i += 1;
        }
        const cap: f32 = @floatFromInt(s.capacity);
        if (self.scrap > cap) self.scrap = @max(cap, self.scrap - s.decay);
        self.paused = !self.room(world, s, false);
    }

    pub const Credit = struct { earned: f32, returned: f32 };

    // ConvertScrapToCash (102ba50) splits generated income from deposited
    // scrap. Only the former contributes to the tower's earnings counter.
    pub fn convert(self: *State, spec: *const Setup) ?Credit {
        const amount = self.scrap * spec.conversion;
        if (amount == 0) return null;
        const result = Credit{ .earned = amount * spec.cash_multiplier - self.deposited, .returned = self.deposited };
        self.deposited = 0;
        self.scrap = 0;
        return result;
    }

    pub fn finish(self: *State, world: *World, s: *const Setup) void {
        self.queue.clearRetainingCapacity();
        if (!s.round_end) return;
        const credit = self.convert(s) orelse return;
        world.cycles[s.weapon].earned += credit.earned;
        world.economy.receive(world, credit.earned * world.data.economy.multiplier);
        world.economy.receive(world, credit.returned);
    }
};

const match = @import("../sim/match.zig");

pub fn forTower(m: *match.Match, id: i64) ?*State {
    const w = if (m.world) |*world| world else return null;
    const slot = @import("abilities/casting.zig").primary(w.data.weapons[0..w.data.firing], id) orelse return null;
    const machine = w.data.weapons[slot].scrapper;
    return if (machine < w.scrappers.len) &w.scrappers[machine] else null;
}

// Bloonscrapper.get_DepositAmount (102d4f0) truncates to whole dollars
// before applying the per-click limit. Overfill contributes to the ceiling.
pub fn price(s: *const Setup, stored: f32, cash: f64) f32 {
    if (!s.storage or s.per_deposit <= 0) return 0;
    const room = (s.max_scrap - stored) / s.per_deposit;
    return @max(0, @trunc(@min(s.deposit, room, @as(f32, @floatCast(cash)))));
}

pub fn deposit(m: *match.Match, t: *match.Tower) !void {
    const s = if (m.profile(t).scrapper) |*spec| spec else return error.NoScrapper;
    try m.ensureBound();
    const state = forTower(m, t.id) orelse return error.NoScrapper;
    const amount = price(s, state.scrap, m.cash);
    if (amount == 0) return error.DepositUnavailable;
    m.cash -= amount;
    const gain = amount * s.per_deposit;
    state.scrap += gain;
    state.deposited += gain;
    m.dirty = true;
}
