//! Track movement, path effects, regrowth and target geometry.
const std = @import("std");
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const Vec = track.Vec;
const Layer = model.Layer;
const status = @import("status.zig");

pub const Bloon = struct {
    encounter: u32 = model.none,
    landing: u32 = 0,
    gliding: bool = false,
    wave: u32 = 0,
    sky: []@import("../towers/sky.zig").Ailments = &.{},
    revealed: bool = false,
    id: u32,
    path: u32,
    layer: u32,
    hp: u32,
    pos: Vec,
    altitude: ?f32 = null,
    distance: f32,
    rotation: f32 = 0,
    axis: Vec = .{ .y = 1 },
    track_speed: f32 = 1,
    invulnerable: bool = false,
    shield_hits: u8 = 0,
    tombstone_frames: u16 = 0,
    revive_as: u32 = model.none,
    revived: bool = false,
    psi: ?@import("../towers/heroes/psi.zig").Hold = null,
    regrow_in: u32 = 0,
    growth_origin: u32 = model.none,
    restored: u32 = 0,
    unpaid: bool = false,
    lost: []const u32 = &.{},
    ancestors: []const u32 = &.{},
    effects: []const status.Active = &.{},
    elapsed: u32 = 0,
    speed: ?f32 = null,
    wind_step: f32 = 0,
    idols: u32 = 0,
    idol_stun: u32 = 0,
    squeeze_until: u32 = 0,
    held_by: u32 = model.none,
    lift: ?Vec = null,
    trance: ?@import("../towers/heroes/trance.zig").Orbit = null,
    knock: ?struct { slot: u32, attack: u32, step: Vec } = null,
    barrage: ?@import("../towers/abilities/barrage.zig").Active = null,
    growth_blocked: bool = false,
    shove_until: u32 = 0,
    shove_owner: i64 = -1,
    shove_factor: f32 = 1,
    zone_scale: f32 = 1,
    zone_blocks_growth: bool = false,
    frozen: bool = false,
    strip: u32 = 0,
    removed: u32 = 0,
    trojan: f32 = 0,
    payout: f32 = 1,
    checked: std.ArrayList(u32) = .empty,
    bonus: u32 = 0,
    cold_bonus: u32 = 0,
    tags: u64 = 0,
    glue: u32 = 0,

    // Zero HP marks a removed slot throughout combat. A resurrected
    // zombie is the exception. Keep its slot live until the next hit but
    // present and debit the actual health left by Bloon.Degrade (12f0160).
    pub fn health(b: *const Bloon) u32 {
        return if (b.revived) 0 else b.hp;
    }

    // Entity.AddBehaviorsOrUpdateModels (12735f0) keeps equal behaviors.
    // Cleansing a shielded layer must not refill spent shield charges.
    // ZombieBloonBehavior.UpdatedModel (137aa40) keeps the original id.
    pub fn changeLayer(b: *Bloon, layers: []const Layer, to: u32, sibling: bool) void {
        const next = &layers[to];
        if (b.encounter != model.none and layers[b.layer].encounter != next.encounter) b.encounter = model.none;
        if (sibling or layers[b.layer].shield_hits != next.shield_hits) b.shield_hits = next.shield_hits;
        if (sibling or b.revive_as == model.none or next.revive_as == model.none) b.revive_as = next.revive_as;
        b.layer = to;
    }

    pub fn tombstone(b: *Bloon, original: u32, frames: u16) void {
        b.layer = original;
        b.tombstone_frames = frames;
        b.invulnerable = true;
        b.speed = 0;
        b.psi = null;
        b.barrage = null;
    }

    // ZombieBloonBehavior.Process (137a780) removes mutators and replaces
    // the root, retaining the entity's position. Mutable.UpdateRootModel
    // (1277920) calls UpdatedModel (12f6220) without a ResetHealth.
    pub fn advanceTombstone(b: *Bloon, world: anytype) void {
        b.tombstone_frames -= 1;
        if (b.tombstone_frames != 0) return;
        const layer = world.data.layers[b.revive_as];
        b.* = .{
            .id = b.id,
            .wave = b.wave,
            .path = b.path,
            .distance = b.distance,
            .pos = b.pos,
            .rotation = b.rotation,
            .axis = b.axis,
            .ancestors = b.ancestors,
            .unpaid = b.unpaid,
            .layer = b.revive_as,
            .hp = 1,
            .revived = true,
        };
        b.affect(world.data.paths[b.path], layer);
    }

    pub fn properties(b: *const Bloon, layer: Layer) u32 {
        return (layer.properties | @as(u32, if (b.frozen) 16 else 0)) & ~(b.strip | b.removed);
    }

    // IgnoreDmgImmunity.PreCollision (1353600). A failed attempt consumes
    // one synced draw per projectile ID. Success mutates the bloon itself.
    pub fn preCollision(b: *Bloon, world: anytype, id: u32) !void {
        const rule = world.resistance orelse return;
        if (b.removed != 0 or std.mem.indexOfScalar(u32, b.checked.items, id) != null) return;
        if (rule.chance >= 1 or world.rng.double() <= rule.chance) {
            b.removed = rule.mask;
        } else try b.checked.append(world.alloc, id);
    }

    pub fn offTrack(b: *const Bloon) bool {
        return b.knock != null or b.squeeze_until != 0 or b.wind_step != 0 or b.held_by != model.none or b.lift != null or
            (b.trance != null and b.trance.?.ended == null);
    }

    // DistanceToPointInfoBloon (12ad690) offsets the entity above
    // the path. Track segment targets keep the raw path height instead.
    fn trackHeight(b: *const Bloon, world: anytype) f32 {
        const cache = world.caches[b.path];
        if (cache.count == 0) return cache.height(b.distance);
        const layer = &world.data.layers[b.layer];
        return cache.height(b.distance) + layer.heightOffset();
    }

    pub fn height(b: *const Bloon, world: anytype) f32 {
        return b.altitude orelse b.trackHeight(world);
    }

    /// MoveWithWind tests distance before moving. ScrapperBloonBehavior
    /// normalizes the full XYZ vector, takes a full step, then tests it.
    pub fn approach(b: *Bloon, world: anytype, to: Vec, z: f32, step: f32, wind: bool) bool {
        const delta = to.sub(b.pos);
        const altitude = b.height(world);
        const dz = z - altitude;
        const squared = delta.len2() + dz * dz;
        if (wind and squared <= step * 1.2 * step * 1.2) {
            b.pos = to;
            b.altitude = null;
            return true;
        }
        if (squared == 0) return true;
        const length = @sqrt(squared);
        const dir = Vec{ .x = delta.x / length, .y = delta.y / length };
        b.pos = b.pos.add(dir.scaled(step));
        b.altitude = altitude + (dz / length) * step;
        const left = z - b.altitude.?;
        return !wind and to.sub(b.pos).len2() + left * left <= step * step;
    }

    pub fn canPush(b: *const Bloon, world: anytype, layer: Layer) bool {
        if (b.offTrack() or layer.slow_immune or @abs(b.pos.x) > 150 or @abs(b.pos.y) > 116) return false;
        return b.distance >= world.data.paths[b.path].spawn - 1.25 * layer.radius;
    }

    pub fn spawn(world: anytype, s: model.Spawn) Bloon {
        const path = world.data.paths[s.path];
        const layer = world.data.layers[s.layer];
        const start = @max(0, path.spawn - 1.25 * layer.radius);
        var bloon = Bloon{ .id = world.next_bloon, .path = s.path, .layer = s.layer, .hp = s.hp, .pos = path.point(world.caches[s.path], start), .distance = start };
        bloon.shield_hits = layer.shield_hits;
        bloon.revive_as = layer.revive_as;
        world.next_bloon += 1;
        if (layer.circles.len != 0) {
            bloon.orient(path.heading(start));
            world.collisionAxis(bloon.layer).* = bloon.axis;
        }
        bloon.affect(path, layer);
        return bloon;
    }

    pub fn affect(b: *Bloon, path: track.Path, layer: Layer) void {
        if (path.effects.len == 0) return;
        const effect = path.effect(b.distance);
        b.invulnerable = if (layer.moab) effect.moab_immune else effect.immune;
        b.track_speed = effect.speed;
    }

    pub fn degrade(b: *Bloon, world: anytype, child: u32, sibling: bool) !void {
        const old = world.data.layers[b.layer];
        const next = world.data.layers[child];
        if (old.grow_frames != 0 and next.grow_frames != 0) {
            const lost = try world.alloc.alloc(u32, b.lost.len + 1);
            // Grow.Process (1350df0) remembers overrideChildWithColor.
            // White and Purple override Pink's default Black parent. Lead
            // overrides Black's default Zebra parent. Fortification is
            // stripped when constructing the replacement color.
            // UpdatedModel (1351330) clears growTo but retains the last
            // override pair. White -> Zebra -> Black -> Pink can therefore
            // regrow White even though the immediate parent was Black.
            const origin = b.growth_origin;
            const override = origin != model.none and world.data.layers[origin].override_child == next.kind;
            lost[0] = if (override) blk: {
                const remembered = world.data.layers[origin];
                if (!remembered.fortified and remembered.camo == next.camo) break :blk origin;
                for (world.data.layers, 0..) |candidate, i| {
                    if (candidate.kind == remembered.kind and !candidate.fortified and candidate.camo == next.camo and candidate.grow_frames != 0)
                        break :blk @intCast(i);
                }
                break :blk origin;
            } else if (next.grow_to == model.none) b.layer else next.grow_to;
            @memcpy(lost[1..], b.lost);
            b.lost = lost;
            if (b.regrow_in == 0) b.regrow_in = old.grow_frames;
        } else {
            b.regrow_in = 0;
            b.growth_origin = model.none;
            b.lost = &.{};
        }
        if (sibling and b.sky.len != 0) b.sky = try world.alloc.dupe(@import("../towers/sky.zig").Ailments, b.sky);
        b.shove_until = 0;
        if (sibling) {
            b.removed = 0;
            b.checked = .empty;
        }
        b.barrage = null;
        // A change of model does not move the original actor. An arc
        // observing destruction (facb50) reads its last published XYZ,
        // including the old elevation until Bloon.Process (12f42b0).
        if (!sibling and old.moab != next.moab) b.altitude = b.height(world);
        b.changeLayer(world.data.layers, child, sibling);
        b.hp = next.hp;
        b.revived = false;
        try status.degrade(world, b, old.moab, sibling);
        // SpawnChildren preserves the original actor's rotation. New
        // siblings get their own path heading after spacing is resolved.
    }

    // A displacement can cross an entrance while resolving a hit, before
    // the normal movement pass runs. Keep the two path indices in sync.
    pub fn pushBack(b: *Bloon, world: anytype, amount: f32, floor: f32) void {
        const p = world.data.paths[b.path];
        b.distance = @min(p.length, b.distance - amount);
        if (p.previous.len == 0) {
            b.distance = @max(0, floor, b.distance);
        } else if (b.distance < 0) {
            const layer = world.data.layers[b.layer];
            if (!track.Cursor.route(world.junctions, world.data.paths, &b.path, &b.distance, layer.moab)) b.distance = 0;
            b.track_speed = 1;
            b.invulnerable = false;
            b.affect(world.data.paths[b.path], layer);
        }
    }

    fn inZone(b: *const Bloon, world: anytype, zone: model.Zone, prior: Layer) bool {
        if (world.clock >= zone.until or zone.invisible and prior.camo or zone.exclude & prior.tags != 0) return false;
        if (zone.include != 0 and zone.include & prior.tags == 0) return false;
        const position = if (zone.air == model.none) zone.pos else world.aircraft[zone.air].pos;
        return position.sub(b.pos).len2() <= zone.radius * zone.radius;
    }

    // The factory registers each new entity at its own path position.
    // A shot can hit it before the next movement pass.
    pub fn enterZones(b: *Bloon, world: anytype) !void {
        const prior = world.data.layers[b.layer];
        if (prior.grow_frames == 0) return;
        for (world.data.zones) |zone| {
            if (zone.grow and b.inZone(world, zone, prior)) return status.growthZone(world, b, true);
        }
    }

    pub fn move(b: *Bloon, world: anytype) !bool {
        if (b.psi != null) return true;
        const path = world.data.paths[b.path];
        if (b.landing != 0) {
            if (world.clock < b.landing) return true;
            b.landing = 0;
            b.invulnerable = false;
            b.affect(path, world.data.layers[b.layer]);
        }
        b.zone_scale = if (world.dragging) @import("../towers/shark.zig").speed(world, b) else 1;
        if (b.sky.len != 0) b.zone_scale *= b.sky[0].scale(world.clock);
        if (world.wards.items.len != 0) b.zone_scale *= @import("../towers/abilities/ward.zig").scale(world, b.pos, world.data.layers[b.layer]);
        b.revealed = false;
        var grow_zone = false;
        var groups: u64 = 0;
        for (world.data.zones) |zone| {
            const prior = world.data.layers[b.layer];
            if (groups & zone.group != 0 or !b.inZone(world, zone, prior)) continue;
            if (zone.camo_block) b.revealed = true;
            groups |= zone.group;
            b.zone_scale *= zone.scale;
            grow_zone = grow_zone or (zone.grow and prior.grow_frames != 0);
        }
        try status.growthZone(world, b, grow_zone);
        // Bloon.Process (12f42b0) moves and checks leaks before the
        // attached Grow.Process (1350df0) can replace the active model.
        // Damage already resolved this tick still affects movement.
        if (!b.advancePosition(world)) return false;
        // Grow.Process (1350df0) records the override before checking
        // blockers. An intermediate layer skipped by a hit never runs
        // this callback. CreatedChildren (1362320) copies prior colors.
        if (world.data.layers[b.layer].override_child != null) b.growth_origin = b.layer;
        if (b.regrow_in != 0 and !b.growth_blocked and !b.zone_blocks_growth) b.grow(world);
        return true;
    }

    fn grow(b: *Bloon, world: anytype) void {
        b.regrow_in -= 1;
        if (b.regrow_in != 0 or b.lost.len == 0) return;
        b.changeLayer(world.data.layers, b.lost[0], false);
        b.lost = b.lost[1..];
        b.hp = world.data.layers[b.layer].hp;
        b.revived = false;
        b.restored += 1;
        if (b.effects.len > 0) status.refresh(b, world);
        if (b.lost.len != 0) b.regrow_in = world.data.layers[b.layer].grow_frames;
    }

    fn advancePosition(b: *Bloon, world: anytype) bool {
        var path = world.data.paths[b.path];
        const layer = world.data.layers[b.layer];
        if (b.effects.len > 0) b.elapsed += 1;
        // PatsBigSqueezeWind.Process (135b5f0) returns children to their
        // own path distances. The stun continues on a separate clock.
        if (b.squeeze_until != 0) {
            if (world.tick < b.squeeze_until) return true;
            b.invulnerable = false;
            b.affect(path, layer);
            const to = path.point(world.caches[b.path], b.distance);
            const z = b.trackHeight(world);
            const dz = z - b.height(world);
            if (to.sub(b.pos).len2() + dz * dz > 110.25) {
                _ = b.approach(world, to, z, 3.5, true);
                return true;
            }
            b.squeeze_until = 0;
        }
        if (b.lift != null) return true;
        if (b.trance) |*state| if (state.move(b, world, layer)) return true;
        if (b.held_by != model.none) {
            world.scrappers[b.held_by].move(world, b);
            return true;
        }
        if (b.wind_step > 0) {
            const to = path.point(world.caches[b.path], b.distance);
            if (b.gliding) {
                const dz = b.trackHeight(world) - b.height(world);
                const reach = layer.step * 3;
                if (to.sub(b.pos).len2() + dz * dz > reach * reach) {
                    _ = b.approach(world, to, b.trackHeight(world), b.wind_step, true);
                    return true;
                }
                b.gliding = false;
                b.wind_step = 0;
                b.pos = to;
                b.altitude = null;
                return true;
            }
            if (b.approach(world, to, b.trackHeight(world), b.wind_step, true)) b.wind_step = 0;
            return true;
        }
        if (world.clock < b.idol_stun) b.zone_scale = 0;
        if (world.clock < b.shove_until) b.zone_scale *= b.shove_factor;
        if (world.boss.actors.items.len != 0) b.zone_scale *= @import("../boss/runtime.zig").motion(world, b);
        const speed = if (b.zone_scale != 1 or b.speed != null) (b.speed orelse layer.speed) * b.zone_scale * @as(f32, 1.0 / 60.0) else layer.step;
        const step = speed * b.track_speed * world.map_speed;
        b.distance += step;
        if (b.distance < 0 and path.previous.len == 0) b.distance = 0;
        if ((b.distance >= path.length and path.next.len > 0) or b.distance < 0) {
            if (!track.Cursor.route(world.junctions, world.data.paths, &b.path, &b.distance, layer.moab)) return false;
            path = world.data.paths[b.path];
            b.invulnerable = false;
            b.track_speed = 1;
        }
        if (b.distance >= path.length or b.distance == path.leak or b.distance - layer.radius >= path.leak) return false;
        // Bloon.Process (12f42b0) applies the entrance floor after routing.
        // Split siblings can start behind it even with positive velocity.
        if (layer.radius * 1.25 + b.distance <= path.spawn) b.distance = path.spawn - layer.radius * 1.25;
        b.pos = path.point(world.caches[b.path], b.distance);
        b.altitude = null;
        if (layer.circles.len != 0) {
            var delta = path.heading(b.distance) - b.rotation;
            delta = std.math.clamp(delta - @floor(delta / 360) * 360, 0, 360);
            if (delta > 180) delta -= 360;
            b.orient(b.rotation + delta * std.math.clamp(step * 0.5, 0, 1));
            world.collisionAxis(b.layer).* = b.axis;
        }
        b.affect(path, layer);
        if (b.encounter != model.none and world.boss.actor(b).invulnerable) b.invulnerable = true;
        return true;
    }

    pub fn center(b: *const Bloon, world: anytype) Vec {
        return if (world.cached and !b.offTrack()) world.data.paths[b.path].center(world.caches[b.path], b.distance) else b.pos;
    }

    // All shots in a frame test the same rotated collision circles. Keep
    // the same basis as Vec.rotated, including the f64 trig -> f32 rounding.
    pub fn orient(b: *Bloon, degrees: f32) void {
        if (degrees != b.rotation) b.axis = Vec.forward(degrees);
        b.rotation = degrees;
    }
    pub fn offset(_: *const Bloon, axis: Vec, circle: [3]f32) Vec {
        return @import("../combat/seeking.zig").offset(axis, circle);
    }
};

pub const Point = struct {
    ally: i64 = 0,
    pos: Vec,
    rotation: f32,
    height: f32 = 0,
};

pub const Aim = struct {
    id: u32 = 0,
    offset: Vec = .{},
    point: ?Point = null,
};

pub const Cone = struct { dir: Vec, half: f32, center: ?Vec = null };

fn sharedSight(world: anytype, owner: i64, p: Vec, camo: bool, bases: ?u64) bool {
    for (world.data.providers) |t| {
        if (bases) |mask| if (t.base & mask == 0) continue;
        if (t.owner == owner or !t.supplies or camo and !t.camo) continue;
        const reach = t.reach + @as(f32, if (world.cached) 2 else 0);
        if (p.sub(t.pos).len2() > reach * reach) continue;
        if (t.through or world.data.terrain.clear(t.pos, t.height, p)) return true;
    }
    return false;
}

fn targetOffset(b: *const Bloon, layer: Layer, w: model.Weapon, a: *const model.Attack, world: anytype, center: Vec, distance2: f32) ?Vec {
    const shared = a.shared and sharedSight(world, w.owner, center, layer.camo, a.emitters);
    if (layer.camo and !b.revealed and !a.camo and !shared) return null;
    const through = a.through or shared and a.share_sight;
    const unlimited = shared or a.global;
    const height = w.height + a.eject[2];
    // Targetting.GetTargets (131ac50) takes the centre when the
    // containing path segment is both visible and in range. Only a blimp
    // outside that bracket needs the individual CanHitMoab circle tests.
    const limit = a.reach + @as(f32, if (world.cached) 2 else 0);
    // Attack.GetPathSegmentsInRange (10d6ab0) records lineOfSight
    // separately from isInRange. CanHitMoab (1319ff0) can use that
    // sight line for an in-range circle even outside the center limit.
    const visible = through or blk: {
        if (!world.data.terrain.clear(w.pos, height, center)) break :blk false;
        const offset = Vec{ .x = a.eject[0], .y = a.eject[1] };
        if (!world.cached or !a.check_eject or world.data.terrain.walls.len == 0 or offset.len2() == 0) break :blk true;
        const from = w.pos.add(offset.rotated(center.sub(w.pos).rotation() + a.mount));
        break :blk world.data.terrain.clear(from, height, center);
    };
    if (visible and (unlimited or distance2 <= limit * limit)) return .{};
    if (layer.circles.len == 0) return null;
    for (layer.circles) |circle| {
        const shift = b.offset(world.collisionAxis(b.layer).*, circle);
        const p = b.pos.add(shift);
        const reach = a.reach + circle[2];
        if (!unlimited and p.sub(w.pos).len2() >= reach * reach) continue;
        if (visible or world.data.terrain.clear(w.pos, height, p)) return shift;
    }
    return null;
}

fn elitePriority(b: *const Bloon, path: track.Path, layer: Layer, threshold: f32) f32 {
    const progress = path.progress(b.distance);
    const partial = progress * 1.2 * 0.1;
    if (progress > threshold) return 1e6 + partial;
    if (layer.moab) return partial + layer.danger + 10;
    if (layer.children.len > 1) return @as(f32, @floatFromInt(layer.children.len)) * 10000 + partial + layer.danger;
    return layer.danger;
}

// RandomTarget.GetTarget (1108fb0). Collect only eligible targets and
// draw once. Empty candidate sets do not consume synchronized randomness.
pub fn randomTarget(world: anytype, w: model.Weapon, a: *const model.Attack) !?Aim {
    world.candidates.clearRetainingCapacity();
    for (world.bloons.items) |*b| {
        const layer = world.data.layers[b.layer];
        if (b.hp == 0 or b.invulnerable or !a.filter.allows(layer, b, world)) continue;
        const p = b.center(world);
        const delta = targetOffset(b, layer, w, a, world, p, p.sub(w.pos).len2()) orelse continue;
        try world.candidates.append(world.alloc, .{ .id = b.id, .offset = delta });
    }
    const count: u32 = @intCast(world.candidates.items.len);
    return if (count == 0) null else world.candidates.items[world.rng.between(0, count)];
}

pub fn select(world: anytype, w: model.Weapon, a: *const model.Attack, cone: ?Cone, visible: ?*u32) ?Aim {
    // TargetSniperParagonTargeting.GetTargets (112e430) delegates to
    // the supplying Sniper's main attack.
    if (w.mode == .SniperParagonElite) {
        for (world.data.weapons[world.data.early..world.data.firing]) |source| {
            if (source.owner != w.supplier or source.slot != 0) continue;
            return selectUnmarked(world, source, world.attack(source.attack), cone, visible, &.{});
        }
        return null;
    }
    return selectUnmarked(world, w, a, cone, visible, &.{});
}

pub fn selectUnmarked(world: anytype, w: model.Weapon, a: *const model.Attack, cone: ?Cone, visible: ?*u32, seen: []const u32) ?Aim {
    return selectRemaining(world, w, a, cone, visible, seen, true);
}

pub fn selectRemaining(world: anytype, w: model.Weapon, a: *const model.Attack, cone: ?Cone, visible: ?*u32, seen: []const u32, lineage: bool) ?Aim {
    var target: ?Aim = null;
    var best: f32 = std.math.inf(f32);
    var danger: f32 = -std.math.inf(f32);
    const preferred = if (w.mode == .Close) model.none else world.targets.preferred(.{
        .last = w.mode == .Last,
        // TargetStrongAirUnit.GetTarget (112eeb0) asks BloonManager for
        // Strong directly. TargetStrong (112fd70) scans the First list.
        .strong = w.air != model.none and w.mode == .Strong,
        .exclude_camo = !a.camo and !a.shared,
        .exclude_moab = a.filter.moab == false,
    });
    const count = world.targets.count orelse world.bloons.items.len;
    const limit = a.reach + @as(f32, if (world.cached) 2 else 0);
    const ranked = w.mode == .Strong or w.mode == .Elite or w.prefer_marked or a.preference.len > 0;
    // Path.Process (12af4b0) fills each segment in factory order.
    // GetGlobalBest (131a3e0) tries one proxy ahead of those segments.
    var order = world.factory.order(count);
    var lead: ?u32 = if (preferred == model.none) null else preferred;
    candidates: while (lead orelse order.next()) |index| {
        if (lead != null) lead = null else if (index == preferred) continue;
        const b = &world.bloons.items[index];
        if (b.hp == 0 or b.invulnerable) continue;
        for (seen) |id| {
            if (id == b.id or lineage and std.mem.indexOfScalar(u32, b.ancestors, id) != null) continue :candidates;
        }
        const layer = &world.data.layers[b.layer];
        if (layer.camo and !b.revealed and !a.camo and !a.shared) continue;
        // Path.AddBloon (12ac8b0) stores the segment before movement.
        // A later child attack still aims at the live bloon position.
        const saved = world.cached and !b.offTrack() and index < world.targets.segments.len;
        const segment = if (saved) world.targets.segments[index] else @import("../combat/seeking.zig").Bracket{ .path = b.path, .distance = b.distance };
        const path = &world.data.paths[segment.path];
        const point = if (saved) path.center(world.caches[segment.path], segment.distance) else b.center(world);
        const distance2 = point.sub(w.pos).len2();
        // Attack.GetPathSegmentsInRange and its fast path (10d6ab0,
        // 10d6270) bound the path query before CanHitMoab tests the
        // individual circles. A large rear circle cannot extend it.
        if (world.cached and !a.global and !a.shared and layer.circles.len != 0 and
            !@import("../combat/seeking.zig").inBlimpQuery(distance2, a.reach)) continue;
        if (layer.circles.len == 0 and !a.global and !a.shared and distance2 > limit * limit) continue;
        if (!a.filter.allows(layer.*, b, world)) continue;
        if (a.filter.sector) |s| {
            const angle = s[0] + if (a.filter.relative and w.air != model.none) world.aircraft[w.air].angle else 0;
            if (@abs(Vec.forward(angle).angleTo(b.pos.sub(w.pos))) > s[1] * 0.5) continue;
        }
        if (cone) |c| {
            const angle = @abs(c.dir.angleTo(b.pos.sub(c.center orelse w.pos)));
            if (angle > c.half or (c.center == null and angle == c.half)) continue;
        }
        if (a.minimum > 0 and b.pos.sub(w.pos).len2() < a.minimum * a.minimum) continue;
        const left = path.remaining(if (world.cached) path.midpoint(segment.distance) else b.distance);
        const score = if (index == preferred) -std.math.inf(f32) else if (world.cached and b.offTrack()) std.math.floatMax(f32) else switch (w.mode) {
            .Last => -left,
            .Close => distance2,
            else => left,
        };
        var rank: f32 = switch (w.mode) {
            .Strong => layer.danger,
            .Elite => if (a.elite) |threshold| elitePriority(b, path.*, layer.*, threshold) else 0,
            else => 0,
        };
        for (a.preference, 0..) |tag, i| {
            if (layer.tags & tag == 0) continue;
            rank += @floatFromInt(a.preference.len - i);
            break;
        }
        // TargetDesperado.SortTarget (11131a0) is an opt-in priority.
        if (w.prefer_marked) for (b.effects) |effect| {
            if (world.data.effects[effect.spec].mark > 0) {
                rank += 10000;
                break;
            }
        };
        const worse = rank < danger or (rank == danger and score >= best);
        if (worse and visible == null) continue;
        const offset = targetOffset(b, layer.*, w, a, world, point, distance2) orelse continue;
        if (visible) |n| n.* += 1;
        if (worse) continue;
        target = .{ .id = b.id, .offset = offset };
        if (index == preferred and !ranked and visible == null) return target;
        danger = rank;
        best = score;
    }
    return target;
}
