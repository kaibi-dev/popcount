//! Track movement, path effects, regrowth and target geometry.
const std = @import("std");
const geometry = @import("geometry.zig");
const specs = @import("../catalog/types/bloon.zig");
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const Vec = track.Vec;
const Layer = model.Layer;
const status = @import("status.zig");

pub const Bloon = specs.Bloon;

// GetTotalBloonHealth (1308130) and GetCurrentTotalHealthPrecise
// (13075b0) follow only the first child at each split (13081a0).
// Effective health includes siblings and overstates the damage needed.
pub fn totalHealth(layers: []const model.Layer, b: *const Bloon) !u32 {
    var health = b.hp;
    var layer = &layers[b.layer];
    for (0..layers.len) |_| {
        if (layer.children.len == 0) return health;
        layer = &layers[layer.children[0]];
        health +|= layer.hp;
    }
    return error.InvalidLayer;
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

// IgnoreDmgImmunity.PreCollision (1353600). A failed attempt consumes
// one synced draw per projectile ID. Success mutates the bloon itself.
pub fn preCollision(b: *Bloon, world: anytype, id: u32) !void {
    const rule = world.resistance orelse return;
    if (b.removed != 0 or std.mem.indexOfScalar(u32, b.checked.items, id) != null) return;
    if (rule.chance >= 1 or world.rng.double() <= rule.chance) {
        b.removed = rule.mask;
    } else try b.checked.append(world.alloc, id);
}

/// MoveWithWind tests distance before moving. ScrapperBloonBehavior
/// normalizes the full XYZ vector, takes a full step, then tests it.
pub fn approach(b: *Bloon, world: anytype, to: Vec, z: f32, step: f32, wind: bool) bool {
    const delta = to.sub(b.pos);
    const altitude = geometry.height(b, world);
    const dz = z - altitude;
    const squared = delta.len2() + dz * dz;
    // MoveWithWind.Process (135a620) removes the mutator without
    // snapping. The next ordinary path step writes the track position.
    if (wind and squared <= step * 1.2 * step * 1.2) return true;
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
    // RemoveAllMutators (12f46c0) runs before CopyMutatorsFromBloon
    // (12ef650). Skywarden states are absent from the exemptions (130bfb0).
    if (sibling and b.sky.len != 0) b.sky = try world.alloc.dupe(@import("../towers/sky.zig").Ailments, b.sky);
    // Galvanized.Initialise (fe5a00) marks the stun as persistent.
    if (old.moab and b.sky.len != 0) b.sky[0] = .{ .stunned = b.sky[0].stunned };
    b.shove_until = 0;
    if (sibling) {
        b.removed = 0;
        b.checked = .empty;
    }
    b.barrage = null;
    // A change of model does not move the original actor. An arc
    // observing destruction (facb50) reads its last published XYZ,
    // including the old elevation until Bloon.Process (12f42b0).
    if (!sibling and old.moab != next.moab) b.altitude = geometry.height(b, world);
    // SpawnChildren.CreatedChildren (1362320) clears the MOAB's mutators.
    // Zoned.Process (29ab3a0) still considers this actor inside. Only new
    // siblings get BloonEnter (10c0f80) without first leaving the zone.
    if (old.moab and !sibling) {
        if (world.process_list.slow_zones.get(b.id)) |entries| {
            for (entries.items) |*e| e.cleared = true;
        }
    }
    // Clearing AddBossSkinMutator (131ce40) also clears alwaysRecordsDamage.
    // The zero lowestLayerNumber of a boss emission survives the split.
    if (old.moab and b.wave == model.none) b.unpaid = true;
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
    if (world.forests.len != 0) try @import("../towers/forest.zig").enter(world, b);
    if (world.data.graves.len != 0) try @import("../towers/necro.zig").updateZone(world, b.id, b.pos);
    for (b.effects) |e| {
        if (world.data.effects[e.spec].event == .CarryProjectileModel)
            try status.emitCarry(world, b, e.spec, e.weapon, e.start);
    }
    const prior = world.data.layers[b.layer];
    if (prior.grow_frames == 0) return;
    for (world.data.zones) |zone| {
        if (zone.grow and inZone(b, world, zone, prior)) return status.growthZone(world, b, true);
    }
}

pub fn move(b: *Bloon, world: anytype) !bool {
    if (world.data.graves.len != 0) try @import("../towers/necro.zig").updateZone(world, b.id, b.pos);
    if (b.psi != null) return true;
    const path = world.data.paths[b.path];
    if (b.landing != 0) {
        if (world.clock < b.landing) return true;
        b.landing = 0;
        b.invulnerable = false;
        b.affect(path, world.data.layers[b.layer]);
    }
    // ProcessMute (1276ef0) removes Galvanized.Stun before moving.
    // Applying that model also installs a previously queued Windlash.
    if (b.sky.len != 0 and b.sky[0].stunned != 0 and b.sky[0].stunned == world.clock)
        try @import("../towers/sky.zig").applyWind(world, b);
    b.zone_scale = if (world.dragging) @import("../towers/shark.zig").speed(world, b) else 1;
    if (b.sky.len != 0) b.zone_scale *= b.sky[0].scale(world.clock);
    const wards = @import("../towers/abilities/ward.zig");
    if (world.wards.items.len != 0) try wards.update(world, b.id, b.pos, world.data.layers[b.layer], false);
    b.revealed = false;
    if (world.data.zones.len != 0 or world.process_list.slow_zones.entries.items.len != 0 or b.zone_blocks_growth)
        try updateZones(b, world);
    // Bloon.Process (12f42b0) moves and checks leaks before the
    // attached Grow.Process (1350df0) can replace the active model.
    // Damage already resolved this tick still affects movement.
    if (!advancePosition(b, world)) return false;
    if (world.wards.items.len != 0) try wards.update(world, b.id, b.pos, world.data.layers[b.layer], true);
    // Grow.Process (1350df0) records the override before checking
    // blockers. An intermediate layer skipped by a hit never runs
    // this callback. CreatedChildren (1362320) copies prior colors.
    if (world.data.layers[b.layer].override_child != null) b.growth_origin = b.layer;
    if (b.regrow_in != 0 and !b.growth_blocked and !b.zone_blocks_growth) grow(b, world);
    return true;
}

fn updateZones(b: *Bloon, world: anytype) !void {
    var grow_zone = false;
    const prior = world.data.layers[b.layer];
    const active = &world.process_list.slow_zones;
    var current = active.getPtr(b.id);
    if (current) |entries| {
        var kept: usize = 0;
        for (entries.items) |e| {
            if (e.zone.group == 0) {
                if (!@import("../towers/abilities/ward.zig").activeZone(world, e.zone)) continue;
            } else {
                for (world.data.zones) |z| {
                    if (std.meta.eql(z, e.zone)) break;
                } else continue;
                if (!inZone(b, world, e.zone, prior)) continue;
            }
            entries.items[kept] = e;
            kept += 1;
        }
        entries.items.len = kept;
    }
    for (world.data.zones) |zone| {
        if (!inZone(b, world, zone, prior)) continue;
        if (zone.camo_block) b.revealed = true;
        grow_zone = grow_zone or (zone.grow and prior.grow_frames != 0);
        if (zone.scale == 1) continue;
        if (current == null) {
            try active.put(world.alloc, b.id, .empty);
            current = active.getPtr(b.id).?;
        }
        for (current.?.items) |e| {
            if (std.meta.eql(e.zone, zone)) break;
        } else try current.?.append(world.alloc, .{ .zone = zone });
    }
    // BloonEnter (10c0f80) inserts a new mutator ahead of the older
    // one. BloonExit (10c1050) removes that particular source.
    if (current) |entries| {
        var groups: u64 = 0;
        var ward = false;
        var zones = std.mem.reverseIterator(entries.items);
        while (zones.next()) |e| {
            if (e.cleared or groups & e.zone.group != 0) continue;
            if (e.zone.group == 0) {
                if (ward) continue;
                ward = true;
            }
            groups |= e.zone.group;
            b.zone_scale *= e.zone.scale;
        }
    }
    try status.growthZone(world, b, grow_zone);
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

pub fn speedFrames(b: *const Bloon, layer: Layer) f32 {
    return if (b.zone_scale != 1 or b.speed != null) (b.speed orelse layer.speed) * b.zone_scale * @as(f32, 1.0 / 60.0) else layer.step;
}

pub fn turnAlongPath(b: *Bloon, heading: f32, step: f32) void {
    var delta = heading - b.rotation;
    delta = std.math.clamp(delta - @floor(delta / 360) * 360, 0, 360);
    if (delta > 180) delta -= 360;
    b.orient(b.rotation + delta * std.math.clamp(step * 0.5, 0, 1));
}

fn advancePosition(b: *Bloon, world: anytype) bool {
    var path = &world.data.paths[b.path];
    const layer = &world.data.layers[b.layer];
    if (b.effects.len > 0) b.elapsed += 1;
    // PatsBigSqueezeWind.Process (135b5f0) returns children to their
    // own path distances. The stun continues on a separate clock.
    if (b.squeeze_until != 0) {
        // ProcessMute (1276ef0) counts the actor's own turns. The
        // original actor can move once before its new siblings do.
        const immunity = &world.process_list.squeeze_immunity;
        if (immunity.getPtr(b.id)) |left| {
            left.* -= 1;
            if (left.* == 0) {
                b.invulnerable = false;
                _ = immunity.remove(b.id);
            }
        } else if (world.tick >= b.squeeze_until) b.invulnerable = false;
        if (world.tick < b.squeeze_until) return true;
        if (path.effects.len != 0) b.affect(path.*, layer.*);
        const to = path.point(world.caches[b.path], b.distance);
        const z = geometry.trackHeight(b, world);
        const dz = z - geometry.height(b, world);
        if (to.sub(b.pos).len2() + dz * dz > 110.25) {
            _ = approach(b, world, to, z, 3.5, true);
            return true;
        }
        b.squeeze_until = 0;
    }
    if (b.lift != null) {
        // MoveWithAirUnit.Process (1359350) removes an unattached copy
        // on its first process turn, after the bloon's movement pass.
        if (world.process_list.orphan_lifts.get(b.id)) |until| if (world.tick >= until) {
            _ = world.process_list.orphan_lifts.remove(b.id);
            b.lift = null;
        };
        return true;
    }
    if (b.trance) |state| if (state.ended == null) return true;
    if (b.held_by != model.none) return true;
    if (world.boss.actors.items.len != 0) b.zone_scale *= @import("../boss/runtime.zig").motion(world, b);
    if (b.gliding) return true;
    if (b.wind_step > 0) {
        if (world.process_list.winds.contains(b.id)) return true;
        const to = path.point(world.caches[b.path], b.distance);
        if (approach(b, world, to, geometry.trackHeight(b, world), b.wind_step, true)) b.wind_step = 0;
        return true;
    }
    if (world.clock < b.idol_stun) b.zone_scale = 0;
    if (world.clock < b.shove_until) b.zone_scale *= b.shove_factor;
    const speed = speedFrames(b, layer.*);
    const step = speed * b.track_speed * world.map_speed;
    b.distance += step;
    if (b.distance < 0 and path.previous.len == 0) b.distance = 0;
    if ((b.distance >= path.length and path.next.len > 0) or b.distance < 0) {
        if (!track.Cursor.route(world.junctions, world.data.paths, &b.path, &b.distance, layer.moab)) return false;
        path = &world.data.paths[b.path];
        b.invulnerable = false;
        b.track_speed = 1;
    }
    if (b.distance >= path.length or b.distance == path.leak or b.distance - layer.radius >= path.leak) return false;
    // Bloon.Process (12f42b0) applies the entrance floor after routing.
    // Split siblings can start behind it even with positive velocity.
    if (layer.radius * 1.25 + b.distance <= path.spawn) b.distance = path.spawn - layer.radius * 1.25;
    const cache = world.caches[b.path];
    if (cache.count != 0) {
        const p = cache.sample(b.distance);
        b.pos = .{ .x = p.x, .y = p.y - 4 };
    } else b.pos = path.point(cache, b.distance);
    b.altitude = null;
    if (layer.circles.len != 0) {
        turnAlongPath(b, path.heading(b.distance), step);
        world.collisionAxis(b.layer).* = b.axis;
    }
    if (path.effects.len != 0) b.affect(path.*, layer.*);
    if (b.encounter != model.none and world.boss.actor(b).invulnerable) b.invulnerable = true;
    return true;
}

pub const Point = specs.Point;
pub const Aim = specs.Aim;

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

// Targetting.GetTargets (131ac50) falls back to CollisionGrid for
// off-track bloons. MoveNext (2ac0880) includes their radius.
fn targetLimit(reach: f32, cached: bool, b: *const Bloon, radius: f32) f32 {
    if (!cached) return reach;
    return reach + if (b.offTrack()) radius else @as(f32, 2);
}

fn targetOffset(b: *const Bloon, layer: Layer, w: model.Weapon, a: *const model.Attack, world: anytype, center: Vec, distance2: f32) ?Vec {
    const shared = a.shared and sharedSight(world, w.owner, center, layer.camo, a.get(.emitters));
    if (layer.camo and !b.revealed and !a.camo and !shared) return null;
    const through = a.through or shared and a.value(.share_sight);
    // TargetFirstSharedRange.GetTargets (11153e0) selects the global
    // grid by attack range. Advanced Intel also sets the tower UI flag.
    const unlimited = shared or (if (a.shared) a.reach > 999 else a.global);
    const height = w.height + a.eject[2];
    // Targetting.GetTargets (131ac50) takes the centre when the
    // containing path segment is both visible and in range. Only a blimp
    // outside that bracket needs the individual CanHitMoab circle tests.
    const limit = targetLimit(a.reach, world.cached, b, layer.radius);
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
    // TargetSupplierSharedRange.GetTargets (1130850) only presents
    // segments in the merged tower grid to the shared emitter.
    if (layer.circles.len == 0 or a.shared) return null;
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

// RandomTarget.GetTarget (1108fb0) requests First. Targetting.GetTargets
// (131ac50) visits the global leader, then segments in remaining-distance
// order (10d5cf0), preserving factory order within each segment.
pub fn randomTarget(world: anytype, w: model.Weapon, a: *const model.Attack) !?Aim {
    const Order = struct {
        world: @TypeOf(world),
        preferred: u32,

        fn remaining(o: @This(), aim: Aim) f32 {
            const i = o.world.indexOf(aim.id).?;
            if (i == o.preferred) return -std.math.inf(f32);
            const b = &o.world.bloons.items[i];
            if (b.offTrack()) return std.math.inf(f32);
            const path = &o.world.data.paths[b.path];
            return path.remaining(path.midpoint(b.distance));
        }

        fn less(o: @This(), lhs: Aim, rhs: Aim) bool {
            return o.remaining(lhs) < o.remaining(rhs);
        }
    };
    world.candidates.clearRetainingCapacity();
    var order = world.factory.order(world.targets.count orelse world.bloons.items.len);
    while (order.next()) |i| {
        const b = &world.bloons.items[i];
        const layer = world.data.layers[b.layer];
        if (b.hp == 0 or b.invulnerable or !@import("../combat/eval.zig").allows(a.filter, layer, b, world)) continue;
        const p = geometry.center(b, world);
        const delta = targetOffset(b, layer, w, a, world, p, p.sub(w.pos).len2()) orelse continue;
        try world.candidates.append(world.alloc, .{ .id = b.id, .offset = delta });
    }
    const preferred = world.targets.preferred(.{ .last = false, .exclude_camo = !a.camo, .exclude_moab = a.filter.moab == false });
    std.mem.sort(Aim, world.candidates.items, Order{ .world = world, .preferred = preferred }, Order.less);
    // LinqExtensions.RandomElementOrDefault<Target> (1c2bfc0 -> 1c2c060)
    // draws once per candidate, including the first.
    var selected: ?Aim = null;
    for (world.candidates.items, 1..) |candidate, count| {
        if (world.rng.between(0, @intCast(count)) == 0) selected = candidate;
    }
    return selected;
}

pub fn select(world: anytype, w: model.Weapon, a: *const model.Attack, cone: ?Cone, visible: ?*u32) ?Aim {
    return selectWithPreference(world, w, a, cone, visible, a.value(.preference));
}

pub fn selectWithPreference(world: anytype, w: model.Weapon, a: *const model.Attack, cone: ?Cone, visible: ?*u32, preference: []const u64) ?Aim {
    // TargetSniperParagonTargeting.GetTargets (112e430) delegates to
    // the supplying Sniper's main attack.
    if (w.mode == .SniperParagonElite) {
        for (world.data.weapons[world.data.early..world.data.firing]) |source| {
            if (source.owner != w.supplier or source.slot != 0) continue;
            return selectUnmarked(world, source, world.attack(source.attack), cone, visible, &.{});
        }
        return null;
    }
    return selectRanked(world, w, a, cone, visible, &.{}, true, preference);
}

pub fn selectUnmarked(world: anytype, w: model.Weapon, a: *const model.Attack, cone: ?Cone, visible: ?*u32, seen: []const u32) ?Aim {
    return selectRemaining(world, w, a, cone, visible, seen, true);
}

pub fn selectRemaining(world: anytype, w: model.Weapon, a: *const model.Attack, cone: ?Cone, visible: ?*u32, seen: []const u32, lineage: bool) ?Aim {
    return selectRanked(world, w, a, cone, visible, seen, lineage, a.value(.preference));
}

fn selectRanked(world: anytype, w: model.Weapon, a: *const model.Attack, cone: ?Cone, visible: ?*u32, seen: []const u32, lineage: bool, preference: []const u64) ?Aim {
    const filtered = world.targets.range.enabled and world.fires.items.len == 0 and
        !a.global and !a.shared and a.reach >= 0;
    if (filtered and !world.targets.range.overlaps(w.pos, a.reach)) return null;
    var scan = world.targets.range.scan();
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
    const ranked = w.mode == .Strong or w.mode == .Elite or w.prefer_marked or preference.len > 0;
    // Path.Process (12af4b0) fills each segment in factory order.
    // GetGlobalBest (131a3e0) tries one proxy ahead of those segments.
    var order = world.factory.order(count);
    var lead: ?u32 = if (preferred == model.none) null else preferred;
    // Targetting.GetTargets (131ac50) appends off-track targets in
    // collision-grid order. The stable Elite sort (1113b00, 1113df0)
    // preserves that order when two priorities round to the same float.
    var grid: ?@import("../combat/grid.zig").Query = null;
    var from_grid = false;
    candidates: while (true) {
        const index = lead orelse (if (filtered) scan.next(w.pos, a.reach) else order.next()) orelse blk: {
            from_grid = true;
            const next = if (grid) |*q| q.candidate() else null;
            break :blk @as(u32, @intCast(next orelse break :candidates));
        };
        if (lead != null) lead = null else if (index == preferred) continue;
        if (index >= count) continue;
        const b = &world.bloons.items[index];
        if (b.hp == 0 or b.invulnerable) continue;
        const off_track = world.cached and b.offTrack();
        if (world.cached and from_grid != off_track) {
            if (!from_grid and grid == null) grid = world.collisions.query(w.pos, if (a.global or a.shared) 404 else a.reach, false, false);
            continue;
        }
        for (seen) |id| {
            if (id == b.id or lineage and std.mem.indexOfScalar(u32, b.ancestors, id) != null) continue :candidates;
        }
        const layer = &world.data.layers[b.layer];
        // Targetting.GetTargets (131ac50) enumerates off-track bloons
        // through CollisionState.MoveNext (2ac0880), including the
        // additional collision circles of a carried blimp.
        if (from_grid and !grid.?.matches(b.pos, layer.radius, layer.circles, world.collisionAxis(b.layer).*)) continue;
        if (layer.camo and !b.revealed and !a.camo and !a.shared) continue;
        // Path.AddBloon (12ac8b0) stores the segment before movement.
        // A later child attack still aims at the live bloon position.
        const saved = world.cached and !off_track and index < world.targets.segments.len;
        const segment = if (saved) world.targets.segments[index] else @import("../combat/seeking.zig").Bracket{ .path = b.path, .distance = b.distance };
        const path = &world.data.paths[segment.path];
        // Attack.GetPathSegmentsInRange (10d6ab0) builds the candidate
        // list before Targetting.GetGlobalBest (131a3e0) looks up its proxy.
        if (world.cached and !off_track and !path.canTargetSegment(segment.distance, a.filter.moab)) continue;
        const point = if (world.cached and !off_track) path.center(world.caches[segment.path], segment.distance) else b.pos;
        const distance2 = point.sub(w.pos).len2();
        // Attack.GetPathSegmentsInRange and its fast path (10d6ab0,
        // 10d6270) bound the path query before CanHitMoab tests the
        // individual circles. A large rear circle cannot extend it.
        if (world.cached and !a.global and !a.shared and layer.circles.len != 0 and
            !@import("../combat/seeking.zig").inBlimpQuery(distance2, a.reach)) continue;
        const limit = targetLimit(a.reach, world.cached, b, layer.radius);
        if (layer.circles.len == 0 and !a.global and !a.shared and distance2 > limit * limit) continue;
        // No lower-ranked target can affect the result unless the caller
        // also requested a visibility count. Test cheap ranks before LOS
        // and angular filters, which may require multiple CRT calls.
        const left = path.remaining(if (world.cached) path.midpoint(segment.distance) else b.distance);
        // TargetStrongAirUnit.GetTarget (112eeb0) tries the global best
        // first, then scans the unsorted path segments (130b070).
        const air_strong = w.air != model.none and a.filter.relative;
        const score = if (index == preferred) -std.math.inf(f32) else if (off_track) std.math.floatMax(f32) else switch (w.mode) {
            .Last => -left,
            .Strong => if (air_strong) -left else left,
            .Close => distance2,
            else => left,
        };
        if (!ranked and visible == null and score >= best) continue;
        if (!@import("../combat/eval.zig").allows(a.filter, layer.*, b, world)) continue;
        if (a.filter.sector) |s| {
            const angle = s[0] + if (a.filter.relative and w.air != model.none) world.aircraft[w.air].angle else 0;
            if (@abs(Vec.forward(angle).angleTo(b.pos.sub(w.pos))) > s[1] * 0.5) continue;
        }
        if (cone) |c| {
            const angle = @abs(c.dir.angleTo(b.pos.sub(c.center orelse w.pos)));
            if (angle > c.half or (c.center == null and angle == c.half)) continue;
        }
        if (a.minimum > 0 and b.pos.sub(w.pos).len2() < a.minimum * a.minimum) continue;
        var rank: f32 = switch (w.mode) {
            .Strong => if (!air_strong) layer.danger else if (index == preferred) std.math.inf(f32) else -@as(f32, @floatFromInt(segment.path)),
            .Elite => if (a.get(.elite)) |threshold| elitePriority(b, path.*, layer.*, threshold) else 0,
            else => 0,
        };
        for (preference, 0..) |tag, i| {
            if (layer.tags & tag == 0) continue;
            rank += @floatFromInt(preference.len - i);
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
