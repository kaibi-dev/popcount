//! Skywarden projectile stacks. Each hit reads the previous stage before
//! installing the next one. The weapon, projectile and bloon clocks are
//! deliberately separate so two arrows in one burst can advance one target.
const std = @import("std");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const projectile = @import("../combat/projectile.zig");
const Shot = projectile.Shot;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const Vec = @import("../core/track.zig").Vec;
const status = @import("../bloons/status.zig");
const none = model.none;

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

    fn advance(self: *Stage, clock: u32, duration: u32) u8 {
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

pub const Rod = struct {
    visited: bool = false,
    slot: u32,
    pos: Vec,
    bolt: u32,
    radius: f32,
    interval: u32,
    expiry: u32,
    available: u32 = 0,
};

fn conditions(b: *Bloon, w: *World) !*Ailments {
    if (b.sky.len == 0) {
        b.sky = try w.alloc.alloc(Ailments, 1);
        b.sky[0] = .{};
    }
    return &b.sky[0];
}

fn emit(w: *World, slot: u32, id: u32, b: *const Bloon, angle: f32) !void {
    const batch = projectile.Emission{ .weapon = slot, .attack = id, .pos = b.pos, .direction = angle, .height = b.height(w) };
    try batch.release(w);
}

fn bolt(w: *World, slot: u32, id: u32, b: *const Bloon) !void {
    const start = w.created.items.len;
    try emit(w, slot, id, b, 0);
    for (w.created.items[start..]) |*s| s.target = b.id;
}

// EmitWindVacuum (101ed10) excludes the source layer and keeps its
// position. EmissionAtClosestPathSegment.Emit (f27ea0, f3f390) picks
// the rail independently, using squared distance to each segment point.
fn vacuum(w: *World, slot: u32, id: u32, b: *const Bloon) !void {
    var best: f32 = std.math.inf(f32);
    var lane: u32 = none;
    var distance: f32 = 0;
    for (w.data.paths, w.caches, 0..) |path, cache, i| {
        if (!path.enabled or path.hidden) continue;
        var start: f32 = 0;
        while (start < path.length) : (start += 7) {
            const center = path.midpoint(start);
            const d = path.pathPoint(cache, center).sub(b.pos).len2();
            if (d >= best) continue;
            best = d;
            lane = @intCast(i);
            distance = center;
        }
    }
    if (lane == none) return;
    const batch = projectile.Emission{ .weapon = slot, .attack = id, .pos = b.pos, .height = b.height(w), .previous = &.{b.id} };
    const first = w.created.items.len;
    try batch.release(w);
    for (w.created.items[first..]) |*s| {
        s.motion.rail = .{ .path = lane, .distance = distance, .offset = .{}, .dz = 0, .reverse = false };
    }
}

// EmitOnDamageWithState subscribes to layer changes (fe0eb0) and
// destruction (fe0ef0). Surviving damage alone cannot create remains.
pub fn degraded(w: *World, shot: *const Shot, b: *const Bloon, rules: []const Rule) !void {
    const layer = w.data.layers[b.layer];
    for (rules) |rule| if (rule == .remains) {
        const q = rule.remains;
        if (q.popped and layer.children.len != 0 and b.trojan == 0) continue;
        if (q.tags != 0 and q.tags & layer.tags == 0 or !inState(w, b, q.states)) continue;
        // TryEmit (fe1040) uses the struck layer's live position and ID.
        const batch = projectile.Emission{ .weapon = shot.weapon, .attack = q.patch, .pos = b.pos, .height = b.height(w), .previous = &.{b.id} };
        try batch.release(w);
    };
}

// Windlash.Collide (101e160) gives wind to the first contact only, but
// subsequent pierce contacts still receive and advance the combo.
fn gust(w: *World, b: *Bloon, rule: Rule) void {
    const q = rule.wind;
    const layer = w.data.layers[b.layer];
    if (layer.bad or (layer.moab and !q.moab) or !b.canPush(w, layer) or b.wind_step != 0) return;
    const distance = q.low + w.rng.single() * (q.high - q.low);
    b.altitude = b.height(w);
    @import("../combat/impact.zig").move(w, b, layer.radius, distance);
    b.wind_step = layer.step * q.speed;
}

fn slow(w: *World, slot: u32, b: *Bloon, rule: Rule, nearby: bool) !void {
    const q = rule.chill;
    const layer = w.data.layers[b.layer];
    if (layer.slow_immune or layer.bad or (layer.moab and !q.moab)) return;
    if (q.slows) |ids| {
        const index: usize = (if (layer.moab) @as(usize, 2) else 0) + @as(usize, @intFromBool(nearby));
        return status.attach(w, b, ids[index], slot, 0);
    }
    const s = try conditions(b, w);
    if (s.slow_until > w.clock) return;
    // Chilled.Collide (fbfa00) attaches the slow before this tick's
    // mutator update. Its last movement tick is one before expiry.
    s.slow_until = w.clock +| (q.slow -| 1);
    s.slow = if (layer.moab) (if (nearby) q.second else q.first) else if (nearby) q.radius_multiplier else q.multiplier;
}

fn shrapnel(w: *World, shot: *Shot, b: *Bloon, rule: Rule) !void {
    const q = rule.chill;
    if (q.count == 0) return;
    // Chilled.EmitIceShrapnel (fbff20) asks for Close around the
    // projectile, then emits from the struck bloon. ShrapnelFilter
    // (fc1550) rejects the source, BADs, bosses and slow-immune layers.
    var targets: [1024]struct { distance: f32, position: Vec, id: u32 } = undefined;
    var count: usize = 0;
    var order = w.factoryOrder();
    while (order.next()) |i| {
        const target = &w.bloons.items[i];
        const layer = w.data.layers[target.layer];
        if (target.hp == 0 or target.id == b.id or layer.bad or layer.is_boss or layer.slow_immune) continue;
        const segment = if (i < w.brackets.items.len) w.brackets.items[i] else @import("../combat/seeking.zig").Bracket{ .path = target.path, .distance = target.distance };
        const center = if (w.cached and !target.offTrack()) w.data.paths[segment.path].center(w.caches[segment.path], segment.distance) else target.pos;
        const d = center.sub(shot.pos).len2();
        if (count == q.count and targets[count - 1].distance <= d) continue;
        const offset = @import("../combat/lightning.zig").hitOffset(shot, target, w, q.reach, segment) orelse continue;
        count = @min(count + 1, q.count);
        var at = count - 1;
        while (at > 0 and targets[at - 1].distance > d) : (at -= 1) targets[at] = targets[at - 1];
        targets[at] = .{ .distance = d, .position = target.pos.add(offset), .id = target.id };
    }
    for (targets[0..count]) |target| {
        const first = w.created.items.len;
        const batch = projectile.Emission{ .weapon = shot.weapon, .attack = q.shard, .pos = b.pos, .height = b.height(w), .previous = &.{b.id} };
        try batch.release(w);
        const delta = target.position.sub(b.pos);
        const length = @sqrt(delta.len2());
        for (w.created.items[first..]) |*child| {
            if (length > 0) child.dir = .{ .x = delta.x / length, .y = delta.y / length };
            child.target = target.id;
            // WintersMercyTowerBuff.UpdateDamage (e2e140) mutates the
            // tower model, which includes the shard in the parent shot.
            child.motion.winter_bonus = shot.motion.winter_bonus;
            if (shot.motion.pierce_grant) if (w.data.weapons[shot.weapon].sky) |cfg| grantPierce(child, cfg);
        }
    }
}

fn inState(w: *World, b: *const Bloon, names: []const []const u8) bool {
    if (names.len == 0) return true;
    for (names) |name| if (status.hasKey(b, w, name)) return true;
    return false;
}

fn newRod(w: *World, shot: *Shot, b: *const Bloon, rule: Rule) !void {
    const q = rule.rod;
    // LightningRodEmit.Collide starts the projectile's own cooldown
    // before the manager checks for another rod in the same area.
    if (shot.motion.rod_ready > shot.elapsed) return;
    shot.motion.rod_ready = shot.elapsed +| q.cooldown;
    const weapon = w.data.weapons[shot.weapon];
    var available: u32 = 0;
    for (w.rods.items) |r| {
        if (w.data.weapons[r.slot].owner != weapon.owner) continue;
        if (r.pos.sub(b.pos).len2() < q.spacing * q.spacing) return;
        available = r.available;
    }
    // LightningRod.GetRadius (feeb00) adds the tower's range bonus.
    const bonus = if (q.scale) w.attack(weapon.attack).reach - q.base else 0;
    try w.rods.append(w.alloc, .{ .slot = shot.weapon, .pos = b.pos, .bolt = q.bolt, .radius = q.radius + bonus, .interval = q.interval, .expiry = w.clock +| q.lifespan, .available = available });
    // LightningRodEmit.Collide (fede90) creates an independent projectile
    // at the victim's position as well as registering it with the manager.
    if (q.projectile != none) {
        const rod = projectile.Emission{ .weapon = shot.weapon, .attack = q.projectile, .pos = b.pos, .height = b.height(w) };
        try rod.release(w);
    }
}

pub const Impact = struct { damage: u32, stun_damage: u32 };

pub fn strike(w: *World, shot: *Shot, b: *Bloon, rules: []const Rule, points: u32) !Impact {
    var stun_damage: u32 = 0;
    var damage = points;
    const layer = w.data.layers[b.layer];
    for (rules) |r| switch (r) {
        .wind => |q| {
            const s = try conditions(b, w);
            const prior = s.wind.advance(w.clock, q.duration);
            if (prior >= 2) try emit(w, shot.weapon, q.arrow, b, shot.dir.rotation());
            if (prior >= 3) try vacuum(w, shot.weapon, q.vacuum, b);
            s.gust = if (shot.motion.sky_hit) none else shot.attack;
            if (!shot.motion.sky_hit) {
                gust(w, b, r);
                s.repeat = w.clock +| q.interval;
                w.gust_until = @max(w.gust_until, s.wind.until);
            }
            shot.motion.sky_hit = true;
        },
        .chill => |q| {
            const s = try conditions(b, w);
            const prior = s.chill.advance(w.clock, q.duration);
            if (!shot.motion.sky_hit) try slow(w, shot.weapon, b, r, false);
            shot.motion.sky_hit = true;
            if (prior >= 2) for (w.bloons.items) |*other| {
                if (other.hp != 0 and b.id != other.id and other.pos.sub(shot.pos).len2() <= q.radius * q.radius) try slow(w, shot.weapon, other, r, true);
            };
            if (prior >= 3 and !shot.motion.shards) {
                try shrapnel(w, shot, b, r);
                shot.motion.shards = true;
            }
        },
        .charge => |q| {
            // Galvanized.Collide (fe55d0) installs a new mutator only
            // on the first victim. Later contacts can refresh an existing
            // charge, but cannot start one or deal the stun hit.
            if (shot.motion.sky_hit and (b.sky.len == 0 or b.sky[0].charge.until <= w.clock)) continue;
            const s = try conditions(b, w);
            const prior = s.charge.advance(w.clock, q.duration);
            if (prior >= 3 and !shot.motion.sky_hit and s.stunned <= w.clock) {
                // Galvanized.Stun (fe6120) deals damage before the
                // separate application of the stun mutator.
                stun_damage +|= q.damage;
                if (!layer.bad and !layer.slow_immune) {
                    // Initialise (fe5a00) builds the duration table from
                    // the bolt's tag overrides. Stun takes the first match.
                    var frames = (q.stun / 60) * 60;
                    for (w.attack(q.bolt).sky) |mod| {
                        if (mod == .override and mod.override.tags & layer.tags != 0) {
                            frames = @intFromFloat(@max(0, mod.override.extra * 60));
                            break;
                        }
                    }
                    // The first mutator update precedes this tick's move.
                    s.stunned = w.clock +| (frames -| 1);
                }
            }
            shot.motion.sky_hit = true;
            s.charged_by = shot.attack;
            w.charged_until = @max(w.charged_until, s.charge.until);
        },
        .override => |q| if (q.tags & layer.tags != 0) {
            damage +|= @intFromFloat(@max(0, model.roundEven(q.extra)));
        },
        .remains => {},
        .rod => try newRod(w, shot, b, r),
        .explode => {},
    };
    return .{ .damage = damage, .stun_damage = stun_damage };
}

pub fn exhausted(w: *World, shot: *Shot, a: *const model.Attack) !void {
    for (a.sky) |r| if (r == .explode) {
        const q = r.explode;
        if (shot.ttl != 0 and shot.pierce > a.pierce * (1 - q.fraction)) continue;
        const batch = projectile.Emission{ .weapon = shot.weapon, .attack = q.explosion, .pos = shot.pos, .height = shot.height };
        try batch.release(w);
    };
}

// A charge belongs to the bloon. Lightning inherits the slot of the hit
// that discharged it. Damage classes use the game's BloonProperties mask.
fn typeIs(immune: u32, name: []const u8) bool {
    return switch (immune) {
        17 => std.mem.eql(u8, name, "Sharp"),
        1 => std.mem.eql(u8, name, "Shatter"),
        73 => std.mem.eql(u8, name, "Energy"),
        72 => std.mem.eql(u8, name, "Plasma"),
        else => false,
    };
}

pub fn discharge(w: *World, shot: *Shot, b: *Bloon, immune: u32) !void {
    if (b.sky.len != 0) {
        const s = &b.sky[0];
        if (s.charge.until > w.clock and s.cooldown <= w.clock) {
            for (w.attack(s.charged_by).sky) |rule| {
                if (rule != .charge) continue;
                const q = rule.charge;
                for (q.types) |name| if (typeIs(immune, name)) {
                    s.cooldown = w.clock +| q.cooldown;
                    try bolt(w, shot.weapon, q.bolt, b);
                    break;
                };
            }
        }
    }
    // LightningRodManager.OnBloonDamaged (1061700) rejects its own
    // tower's damage. The first rod in range consumes the manager's
    // cooldown even when another rod overlaps the same target.
    if (immune == 72 or immune == 73) for (w.rods.items) |r| {
        const owner = w.data.weapons[r.slot].owner;
        if (w.data.weapons[shot.weapon].owner == owner or r.available > w.clock) continue;
        if (@sqrt(r.pos.sub(b.pos).len2()) > r.radius) continue;
        try bolt(w, r.slot, r.bolt, b);
        for (w.rods.items) |*other| {
            if (w.data.weapons[other.slot].owner == owner) other.available = w.clock +| r.interval;
        }
    };
}

pub fn advance(w: *World) !void {
    var keep: usize = 0;
    for (w.rods.items) |rod| {
        if (rod.expiry <= w.clock or w.data.weapons[rod.slot].sold) continue;
        w.rods.items[keep] = rod;
        keep += 1;
    }
    w.rods.items.len = keep;
    if (keep > 0) for (w.data.weapons[0..w.data.firing], 0..) |*weapon, i| if (weapon.zap) |q| {
        try w.cycles[i].zap.advance(w, @intCast(i), q);
    };
    if (w.gust_until <= w.clock and w.charged_until <= w.clock) return;
    for (w.bloons.items) |*b| {
        if (b.hp == 0 or b.sky.len == 0) continue;
        const s = &b.sky[0];
        if (s.wind.until > w.clock and s.gust != none and b.wind_step == 0 and s.repeat <= w.clock) {
            for (w.attack(s.gust).sky) |r| if (r == .wind) {
                gust(w, b, r);
                s.repeat = w.clock +| r.wind.interval;
            };
        }
        if (s.charge.until <= w.clock) continue;
        for (w.attack(s.charged_by).sky) |r| if (r == .charge) {
            const q = r.charge;
            var mask: u32 = 0;
            for (q.magnet) |name| {
                if (std.mem.eql(u8, name, "Purple")) mask |= 8;
                if (std.mem.eql(u8, name, "Glass")) mask |= 64;
            }
            for (w.shots.items) |*shot| {
                if (shot.step == 0 or w.attack(shot.attack).immune & mask != mask or shot.hasHit(b.id)) continue;
                const delta = b.pos.sub(shot.pos);
                if (delta.len2() > q.radius * q.radius) continue;
                const angle = shot.dir.angleTo(delta);
                if (@abs(angle) <= q.angle) shot.dir = shot.dir.rotated(angle * q.turn);
            }
        };
    }
}

// StatePoppedBasedPierce.OnBloonDamaged (10cad80) only starts a timer
// when the mutator is absent. Later hits do not extend the same grant.
pub fn hit(w: *World, slot: u32, b: *const Bloon, killed: bool) void {
    const cfg = w.data.weapons[slot].sky orelse return;
    const cycle = &w.cycles[slot];
    if (cfg.pierce) |q| if ((cycle.pierce_until == 0 or w.clock > cycle.pierce_until) and inState(w, b, q.states)) {
        cycle.pierce_until = w.clock +| q.duration;
    };
    if (cfg.winter) |q| if (killed and b.frozen) {
        cycle.winter_count += 1;
        if (@as(f32, @floatFromInt(cycle.winter_count)) >= q.count) {
            cycle.winter_count = 0;
            for (&cycle.winter_until) |*until| if (until.* <= w.clock) {
                until.* = w.clock +| q.duration;
                break;
            };
        }
    };
}

// WintersMercyTowerBuff.Process (e2e080) reads its zone after the weapon
// acts. An empty list leaves the previous tier intact. Filter (e2d770)
// queries the Freeze key, independently of the frozen property.
pub fn updateWinter(w: *World, slot: u32) void {
    const weapon = w.data.weapons[slot];
    const q = weapon.sky.?.winter.?;
    const reach = w.attack(weapon.attack).reach;
    // Zoned.Process (29ab3a0) refreshes the membership separately.
    // Consume the prior list before sampling the next one.
    const cycle = &w.cycles[slot];
    if (cycle.winter_in_zone != 0) cycle.winter_tier = @trunc(@as(f32, @floatFromInt(cycle.winter_in_zone)) / q.count);
    cycle.winter_in_zone = 0;
    for (w.bloons.items) |*b| {
        if (b.hp > 0 and b.pos.sub(weapon.pos).len2() <= reach * reach and status.hasKey(b, w, "Freeze")) cycle.winter_in_zone += 1;
    }
}

// PierceMutator.Mutate (10bb9a0) visits all descendant projectile
// models. A later shard inherits the grant as it was at launch.
fn grantPierce(shot: *Shot, cfg: Config) void {
    const q = cfg.pierce orelse return;
    shot.motion.pierce_grant = true;
    if (q.factor > 0) shot.pierce *= q.factor;
    shot.pierce += q.add;
    if (q.cap > 0) shot.pierce = @min(shot.pierce, q.cap);
}

pub fn modify(w: *World, slot: u32, shot: *Shot) void {
    const weapon = w.data.weapons[slot];
    const cfg = weapon.sky orelse return;
    const cycle = &w.cycles[slot];
    // StatePoppedBasedPierce.Process (10caeb0) removes the grant
    // after this tick's weapon processing, including on the deadline.
    if (cycle.pierce_until != 0 and cycle.pierce_until >= w.clock) grantPierce(shot, cfg);
    if (cfg.winter) |q| {
        var extra: f32 = 0;
        for (cycle.winter_until) |until| if (until > w.clock) {
            extra += q.damage;
        };
        const bonus = @min(q.cap, cycle.winter_tier * q.damage) + @min(extra, q.cap);
        shot.motion.winter_bonus = @intFromFloat(@max(0, bonus));
    }
}

pub const Zap = struct { duration: u32, interval: u32, delay: u32, attack: u32 };

// ActivateLightningRodZap.Process (1140c00) follows placement order,
// restarting at the owning tower once all of its current rods were visited.
pub const Chain = struct {
    ready: u32 = 0,
    last: ?Vec = null,

    fn advance(chain: *Chain, w: *World, slot: u32, q: Zap) !void {
        if (w.clock < chain.ready) return;
        const tower = w.data.weapons[slot];
        var active = false;
        for (w.rods.items) |*r| {
            if (w.data.weapons[r.slot].owner != tower.owner) continue;
            active = true;
            if (r.visited) continue;
            const origin = chain.last orelse tower.pos;
            const a = w.attack(q.attack);
            var shot = Shot{ .weapon = slot, .attack = q.attack, .pos = origin, .origin = origin, .height = tower.height, .dir = r.pos.sub(origin), .ttl = a.lifetime, .pierce = a.pierce, .step = a.step, .radius = a.radius, .id = w.next_shot };
            w.next_shot += 1;
            var beam: @import("../combat/line.zig").State = .{};
            try beam.emit(w, .{ .to_target = true, .speed = 0, .from_target = 0, .through = true, .shared = true, .first = none, .end = none }, &shot, origin, r.pos);
            chain.last = r.pos;
            r.visited = true;
            chain.ready = w.clock +| q.delay +| 1;
            return;
        }
        if (active) {
            for (w.rods.items) |*r| if (w.data.weapons[r.slot].owner == tower.owner) {
                r.visited = false;
            };
            chain.last = null;
            chain.ready = w.clock +| q.interval +| 1;
        }
    }
};
