//! Skywarden projectile stacks. Each hit reads the previous stage before
//! installing the next one. The weapon, projectile and bloon clocks are
//! deliberately separate so two arrows in one burst can advance one target.
const std = @import("std");
const geometry = @import("../bloons/geometry.zig");
const specs = @import("../catalog/types/sky.zig");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const projectile = @import("../combat/projectile.zig");
const Shot = projectile.Shot;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const Vec = @import("../core/track.zig").Vec;
const status = @import("../bloons/status.zig");
const none = model.none;
pub const Rule = specs.Rule;
pub const Config = specs.Config;
pub const Stage = specs.Stage;
pub const Ailments = specs.Ailments;
pub const Rod = @import("../sim/state/towers.zig").Sky.Rod;

fn conditions(b: *Bloon, w: *World) !*Ailments {
    if (b.sky.len == 0) {
        b.sky = try w.alloc.alloc(Ailments, 1);
        b.sky[0] = .{};
    }
    return &b.sky[0];
}

fn emit(w: *World, slot: u32, id: u32, b: *const Bloon, angle: f32) !void {
    const batch = projectile.Emission{ .weapon = slot, .attack = id, .pos = b.pos, .direction = angle, .height = geometry.height(b, w) };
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
    const batch = projectile.Emission{ .weapon = slot, .attack = id, .pos = b.pos, .height = geometry.height(b, w), .previous = &.{b.id} };
    const first = w.created.items.len;
    try batch.release(w);
    for (w.created.items[first..]) |*s| {
        s.motion.rail = .{ .path = lane, .distance = distance, .offset = .{}, .dz = 0, .reverse = false };
    }
}

// EmitOnDamageWithState subscribes to layer changes (fe0eb0) and
// destruction (fe0ef0). Surviving damage alone cannot create remains.
pub fn degraded(w: *World, shot: *const Shot, b: *const Bloon, rules: []const Rule, destroyed: bool) !void {
    const layer = w.data.layers[b.layer];
    for (rules) |rule| if (rule == .remains) {
        const q = rule.remains;
        if (q.popped and !destroyed) continue;
        if (q.tags != 0 and q.tags & layer.tags == 0 or !inState(w, b, q.states)) continue;
        // TryEmit (fe1040) uses the struck layer's live position and ID.
        const batch = projectile.Emission{ .weapon = shot.weapon, .attack = q.patch, .pos = b.pos, .height = geometry.height(b, w), .previous = &.{b.id} };
        const start = w.created.items.len;
        try emitRemains(w, shot, batch);
        // TryEmit (fe1040) records the emitting BloonModel. CheckFraction
        // (fe4ba0) assigns the first matching override (fae560) or zero.
        for (w.attack(q.patch).value(.sky)) |effect| if (effect == .explode) {
            const damage = for (w.attack(effect.explode.explosion).value(.sky)) |mod| {
                if (mod == .override and mod.override.tags & layer.tags != 0) break mod.override.extra;
            } else @as(f32, 0);
            for (w.created.items[start..]) |*child| child.remains_damage = @intFromFloat(damage);
        };
    };
}

// Windlash.Collide (101e160) gives wind to the first contact only, but
// subsequent pierce contacts still receive and advance the combo.
// Attatched (1379e50) adds Wind (1379cd0) from inside ApplyMutation.
// The recursion guard (1275420) defers the new model until the next
// mutation, including a layer change in CreatedChildren (1362320).
pub fn applyWind(w: *World, b: *Bloon) !void {
    if (b.hp == 0 or b.sky.len == 0 or b.wind_step != 0) return;
    const s = &b.sky[0];
    if (s.gust == none or s.repeat != none or s.wind.until <= w.clock) return;
    for (w.attack(s.gust).value(.sky)) |rule| if (rule == .wind) {
        const q = rule.wind;
        try @import("../combat/impact.zig").attachWind(w, b, .{
            .low = q.low,
            .high = q.high,
            .chance = 1,
            .speed = q.speed,
            .constant = 0,
            .scale = 1,
            .tags = 0,
            .moab = q.moab,
            .match = 0,
            .inclusive = false,
        });
        // AddWindMutator sets windActive. Process (1379f40) only
        // counts the interval while it is inactive.
        s.repeat = w.clock;
    };
}

fn slow(w: *World, slot: u32, b: *Bloon, rule: Rule, nearby: bool) !void {
    const q = rule.chill;
    const layer = w.data.layers[b.layer];
    if (layer.slow_immune or layer.bad or (layer.moab and !q.moab)) return;
    // Chilled.Collide (fbfa00) takes the direct slow only for matching
    // affectMoab and IsMoab flags. SlowNearby (fc1620) handles both.
    if (!nearby and q.moab != layer.moab) return;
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
        const batch = projectile.Emission{ .weapon = shot.weapon, .attack = q.shard, .pos = b.pos, .height = geometry.height(b, w), .previous = &.{b.id} };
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

// FreezeModel.get_mutator (1534d90) forwards mutationId verbatim.
// The six-layer FrozenRemains freeze has an empty ID. The synthetic
// PCAT label "Freeze" is not a key for GetMutatorsByKey (1276510).
fn hasState(w: *World, b: *const Bloon, name: []const u8) bool {
    if (!std.mem.eql(u8, name, "Freeze")) return status.hasKey(b, w, name);
    for (b.effects) |effect| {
        const spec = w.data.effects[effect.spec];
        if (spec.kind == .FreezeModel and spec.layers == 6 and std.mem.eql(u8, spec.name, "Freeze")) continue;
        if (std.mem.find(u8, spec.name, name) != null) return true;
    }
    return false;
}

fn inState(w: *World, b: *const Bloon, names: []const []const u8) bool {
    if (names.len == 0) return true;
    for (names) |name| if (hasState(w, b, name)) return true;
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
        const rod = projectile.Emission{ .weapon = shot.weapon, .attack = q.projectile, .pos = b.pos, .height = geometry.height(b, w) };
        try rod.release(w);
    }
}

pub const Impact = struct { damage: u32, stun: ?*const Rule };

pub fn strike(w: *World, shot: *Shot, b: *Bloon, rules: []const Rule, points: u32) !Impact {
    var stun: ?*const Rule = null;
    const damage = points;
    const layer = w.data.layers[b.layer];
    for (rules) |*rule| switch (rule.*) {
        .wind => |q| {
            const s = try conditions(b, w);
            // Windlash.Collide (101e160) removes the old lash before
            // adding the next stage. That model update can apply the
            // wind queued by the previous Attatched (1379e50).
            try applyWind(w, b);
            // WindlashBehavior.Process (1379f40) expires the combo
            // after collisions on the final tick of its lifetime.
            const prior = s.wind.advance(w.clock, q.duration +| 1);
            if (prior >= 2) {
                try emit(w, shot.weapon, q.arrow, b, shot.dir.rotation());
            }
            if (prior >= 3) try vacuum(w, shot.weapon, q.vacuum, b);
            // Initialise (1379e70) restarts lifetime on every stage.
            // Only the first contact carries applyWind. Zero means
            // disabled, none means queued, a timestamp means applied.
            s.gust = shot.attack;
            s.repeat = 0;
            if (!shot.motion.sky_hit and !layer.bad and (!layer.moab or q.moab) and @import("../bloons/bloon.zig").canPush(b, w, layer)) {
                s.repeat = none;
                w.gust_until = @max(w.gust_until, s.wind.until);
            }
            shot.motion.sky_hit = true;
        },
        .chill => |q| {
            // Chilled.Collide (fbfa00) gates hitBloon and stack progress
            // on WillDamageBloon. A frozen contact leaves the first slow
            // available for the next eligible target.
            if (b.frozen) continue;
            const s = try conditions(b, w);
            const prior = s.chill.advance(w.clock, q.duration);
            try w.process_list.chill_costs.put(w.alloc, b.id, .{ .cost = q.cost, .duration = q.duration });
            if (!shot.motion.sky_hit) {
                try slow(w, shot.weapon, b, rule.*, false);
                shot.motion.sky_hit = true;
            }
            // SlowNearby has no registered zone on the creation tick.
            if (prior >= 2 and shot.elapsed != 0) for (w.bloons.items[0..@min(w.bloons.items.len, w.brackets.items.len)]) |*other| {
                if (other.hp != 0 and b.id != other.id and other.pos.sub(shot.pos).len2() <= q.radius * q.radius) try slow(w, shot.weapon, other, rule.*, true);
            };
            if (prior >= 3 and !shot.motion.shards) {
                try shrapnel(w, shot, b, rule.*);
                shot.motion.shards = true;
            }
        },
        .charge => |q| {
            // WillDamageBloon (12f66c0) rejects a destroyed actor. A
            // terminal hit cannot consume the first charge assignment.
            if (layer.children.len == 0 and b.hp <= damage) continue;
            // Galvanized.Collide (fe55d0) installs a new mutator only
            // on the first victim. Later contacts can refresh an existing
            // charge, but cannot start one or deal the stun hit.
            if (shot.motion.sky_hit and (b.sky.len == 0 or b.sky[0].charge.until <= w.clock)) continue;
            const s = try conditions(b, w);
            const prior = s.charge.advance(w.clock, q.duration);
            if (prior >= 3 and !shot.motion.sky_hit and s.stunned <= w.clock) stun = rule;
            shot.motion.sky_hit = true;
            s.charged_by = shot.attack;
            if (stun == null) try registerCharge(w, b);
            w.charged_until = @max(w.charged_until, s.charge.until);
        },
        // Galvanized.Stun (fe6120) consumes the bolt's overrides as
        // durations. Damage.Collide (fdca20) does not add them on hit.
        .override => {},
        .remains => {},
        .rod => try newRod(w, shot, b, rule.*),
        .explode => {},
    };
    return .{ .damage = damage, .stun = stun };
}

// Galvanized.Stun (fe6120) reads tags after dealing its damage.
// Bloon.AddMutator (12eec30) forwards the chosen duration to siblings.
pub fn applyStun(w: *World, rule: *const Rule, target: usize, first_child: usize, charge: Stage, source: u32) !void {
    const b = &w.bloons.items[target];
    if (b.hp == 0) return;
    const layer = w.data.layers[b.layer];
    if (layer.bad or layer.slow_immune) return;
    const q = rule.charge;
    var frames = (q.stun / 60) * 60;
    for (w.attack(q.bolt).value(.sky)) |mod| {
        if (mod == .override and mod.override.tags & layer.tags != 0) {
            frames = @intFromFloat(@max(0, mod.override.extra * 60));
            break;
        }
    }
    const until = w.clock +| (frames -| 1);
    // Galvanized.Collide (fe55d0) replaces its stage after Stun.
    const active = try conditions(b, w);
    active.stunned = until;
    active.charge = charge;
    active.charged_by = source;
    try registerCharge(w, b);
    // Newly registered siblings first run ProcessMute (1276ef0) on
    // the following tick. The original host consumes one frame now.
    for (w.bloons.items[first_child..]) |*child| {
        if (child.hp == 0) continue;
        const state = try conditions(child, w);
        state.stunned = w.clock +| frames;
        state.charge = charge;
        state.charged_by = source;
        try registerCharge(w, child);
    }
}

// FrozenRemainsExplosion (fe4ba0) uses the nested projectile
// model, including any grant inherited by the remains (10bb9a0).
fn emitRemains(w: *World, shot: *const Shot, batch: projectile.Emission) !void {
    const start = w.created.items.len;
    try batch.release(w);
    for (w.created.items[start..]) |*child| child.motion.winter_bonus = shot.motion.winter_bonus;
    if (shot.motion.pierce_grant) if (w.data.weapons[shot.weapon].sky) |cfg| {
        for (w.created.items[start..]) |*child| grantPierce(child, cfg);
    };
}

pub fn exhausted(w: *World, shot: *Shot, a: *const model.Attack) !void {
    for (a.value(.sky)) |r| if (r == .explode) {
        const q = r.explode;
        if (shot.ttl != 0 and shot.pierce > a.pierce * (1 - q.fraction)) continue;
        const batch = projectile.Emission{ .weapon = shot.weapon, .attack = q.explosion, .pos = shot.pos, .height = shot.height };
        const start = w.created.items.len;
        try emitRemains(w, shot, batch);
        for (w.created.items[start..]) |*child| child.remains_damage = shot.remains_damage;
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
            for (w.attack(s.charged_by).value(.sky)) |rule| {
                if (rule != .charge) continue;
                const q = rule.charge;
                for (q.types) |name| if (typeIs(immune, name)) {
                    s.cooldown = w.clock +| q.cooldown;
                    // GalvanizedBehavior.EmitProjectile (132cb80) adds
                    // the emitting layer to each bolt's contact history.
                    const first = w.created.items.len;
                    try bolt(w, shot.weapon, q.bolt, b);
                    for (w.created.items[first..]) |*child| try child.remember(w.alloc, b.id);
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

// Model.GetDescendant in GalvanizedBehavior.ProjectileFilter (132dfd0)
// sees the damage and travel models on the nested Windlash projectile.
pub fn windBurst(a: *const model.Attack) bool {
    for (a.value(.sky)) |rule| if (rule == .wind) return true;
    return false;
}

fn magnetic(immune: u32, rule: Rule) bool {
    for (rule.charge.magnet) |name| {
        const mask: u32 = if (std.mem.eql(u8, name, "Purple")) 8 else if (std.mem.eql(u8, name, "Glass")) 64 else return false;
        if (immune & mask == 0) return false;
    }
    return true;
}

// CopyMutatorsFrom (1275fb0) installs the same stage, but the new
// GalvanizedBehavior.Initialise (132d2f0) resets lifetime and cooldown.
pub fn inheritStages(w: *World, b: *Bloon) !void {
    const s = &b.sky[0];
    // WindlashBehavior.Initialise (1379e70) resets windActive.
    // Attatched (1379e50) can queue another gust even after the
    // source actor completed its own MoveWithWind.
    if (s.gust != none and s.wind.until > w.clock) {
        if (b.wind_step == 0 and s.repeat != 0) s.repeat = none;
        for (w.attack(s.gust).value(.sky)) |r| if (r == .wind) {
            s.wind.until = w.clock +| r.wind.duration +| 1;
        };
    }
    if (s.charge.until <= w.clock) return;
    for (w.attack(s.charged_by).value(.sky)) |r| if (r == .charge) {
        s.charge.until = w.clock +| r.charge.duration;
        s.cooldown = 0;
        w.charged_until = @max(w.charged_until, s.charge.until);
        try registerCharge(w, b);
    };
}

fn registerCharge(w: *World, b: *const Bloon) !void {
    const until = b.sky[0].charge.until;
    if (until > w.clock) try w.process_list.register(.{ .galvanized = .{ .bloon = b.id, .until = until, .created = w.clock } });
}

// GalvanizedBehavior.Process (132dd80) observes the target transform
// at this delegate's position in Simulation.Simulate (bf99d0).
pub fn steer(w: *World, b: *const Bloon, created: u32) void {
    for (w.attack(b.sky[0].charged_by).value(.sky)) |rule| if (rule == .charge) {
        const q = rule.charge;
        for (w.shots.items) |*shot| {
            // Zoned.Initialise (29aac50) subscribes to newly created
            // projectiles. Existing ones enter on the first zone pass.
            if (shot.elapsed != 0 and (created + 1 == w.clock or created + shot.elapsed == w.clock)) continue;
            const mask = shot.magnetic_immune orelse continue;
            if (!magnetic(mask, rule)) continue;
            const center = w.process_list.magnets.get(b.id) orelse continue;
            if (center.sub(shot.zone_position orelse shot.origin).len2() > q.radius * q.radius) continue;
            const aim = if (w.indexOf(shot.target)) |i| w.bloons.items[i].pos.add(shot.motion.offset) else shot.motion.end;
            const delta = aim.sub(shot.pos);
            if (@abs(b.pos.angleTo(delta)) > q.angle) continue;
            const angle = std.math.clamp(shot.dir.angleTo(delta), -q.angle, q.angle);
            shot.dir = shot.dir.rotated(angle * q.turn);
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
        try advanceChain(&w.cycles[i].zap, w, @intCast(i), q);
    };
    for (w.shots.items) |*shot| {
        const a = w.attack(shot.attack);
        if (!a.has(.arrival) and !a.has(.deceleration)) continue;
        const burst = for (a.triggers) |trigger| {
            if (trigger.growth != null and windBurst(w.attack(trigger.child))) break w.attack(trigger.child);
        } else null;
        if (burst == null and !a.has(.deceleration)) continue;
        if (burst != null and shot.zone_position == null) shot.dir = Vec.forward(w.cycles[shot.weapon].heading);
        shot.magnetic_immune = (burst orelse a).immune;
    }
    for (w.bloons.items) |*b| {
        if (b.hp == 0 or b.sky.len == 0) continue;
        const s = &b.sky[0];
        if (s.charge.until <= w.clock) continue;
        try w.process_list.magnets.put(w.alloc, b.id, b.pos);
        for (w.attack(s.charged_by).value(.sky)) |r| if (r == .charge) {
            const q = r.charge;
            for (w.shots.items) |*shot| {
                // GalvanizedBehavior.ProjectileFilter (132dfd0) requires TravelStraitModel.
                if (shot.step == 0 or w.attack(shot.attack).has(.deceleration) or !magnetic(w.attack(shot.attack).immune, r) or shot.hasHit(b.id)) continue;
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
    // WintersMercyTowerBuff.OnBloonDestroy (e2dd90) checks the
    // Freeze key on the outgoing model when the last layer dies.
    if (cfg.winter) |q| if (killed and hasState(w, b, "Freeze")) {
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
        if (b.hp > 0 and b.pos.sub(weapon.pos).len2() <= reach * reach and hasState(w, b, "Freeze")) cycle.winter_in_zone += 1;
    }
}

// PierceMutator.Mutate (10bb9a0) visits all descendant projectile
// models. A later shard inherits the grant as it was at launch.
pub fn boostedPierce(base: f32, cfg: Config) f32 {
    const q = cfg.pierce orelse return base;
    var pierce = base;
    if (q.factor > 0) pierce *= q.factor;
    pierce += q.add;
    return if (q.cap > 0) @min(pierce, q.cap) else pierce;
}

fn grantPierce(shot: *Shot, cfg: Config) void {
    if (cfg.pierce == null) return;
    shot.motion.pierce_grant = true;
    shot.pierce = boostedPierce(shot.pierce, cfg);
}

pub fn modify(w: *World, slot: u32, shot: *Shot) !void {
    const weapon = w.data.weapons[slot];
    const cfg = weapon.sky orelse return;
    const cycle = &w.cycles[slot];
    // CreateDistanceProjectileOnExhaustFraction.Initialise (fc4470)
    // and OnDestroy (fc45d0) leave the cached tower intact.
    for (w.attack(shot.attack).triggers) |t| if (t.growth != null) {
        try w.shot_factory.growth.create(w.alloc, shot.id);
        break;
    };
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

pub const Zap = specs.Zap;
pub const Chain = @import("../sim/state/towers.zig").Sky.Chain;

fn advanceChain(chain: *Chain, w: *World, slot: u32, q: Zap) !void {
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
        try @import("../combat/line.zig").emit(&beam, w, .{ .to_target = true, .speed = 0, .from_target = 0, .through = true, .shared = true, .first = none, .end = none }, &shot, origin, r.pos);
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
