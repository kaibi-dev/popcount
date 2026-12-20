//! Active bloon mutations. Effect slices are immutable across a child split.
//! Clocks belong to the affected bloon, including its inherited layer history.
const std = @import("std");
const track = @import("../core/track.zig");
const status_specs = @import("../catalog/types/status.zig");
const eval = @import("../combat/eval.zig");
const geometry = @import("geometry.zig");
const model = @import("../catalog/model.zig");
const Bloon = @import("bloon.zig").Bloon;
const World = @import("../sim/world.zig").World;
const Emission = @import("../combat/projectile.zig").Emission;
const damage = @import("../combat/damage.zig");

const Scale = struct { speed: f32, frames: u32 };
pub const Adjustment = status_specs.Adjustment;
pub const Maim = status_specs.Maim;
pub const Match = status_specs.Match;
pub const Spec = status_specs.Spec;

fn resolve(self: *const Spec, layer: model.Layer, duration: u32) ?Scale {
    return resolveAdjusted(self, layer, duration, self.adjustments);
}

fn resolveAdjusted(self: *const Spec, layer: model.Layer, duration: u32, adjustments: []const Adjustment) ?Scale {
    // The maim table shares a catalog entry. The installed mutator
    // on a BAD is named MaimBad (154b390), not SlowMaimMoab.
    if (layer.bad and badRejects(if (self.maim.len != 0) "MaimBad" else self.name)) return null;
    if (self.kind == .SlowForBloonModel and layer.slow_immune) return null;
    if (self.kind == .FreezeModel and (layer.slow_immune or layer.moab and !self.moabs)) return null;
    var power = self.speed;
    var frames = duration;
    if (self.knockback) |k| {
        // MinibossImmunity.FilterMutation (13577a0) rejects Knockback.
        if (layer.encounter != model.none or layer.slow_immune) return null;
        power = 1 - k[if (layer.moab) @as(usize, 2) else @intFromBool(layer.heavy)];
    }
    if (self.maim.len > 0) {
        // SlowMaimMoab.Collide (1004220) rejects slow-immune hosts
        // first and uses the BAD mutator on minibosses such as Lych Soul.
        if (layer.slow_immune) return null;
        frames = 0;
        for (self.maim) |m| {
            if (m.tags & layer.tags != 0) {
                frames = m.duration;
                break;
            }
        }
        if (frames == 0 and layer.encounter != model.none) frames = self.maim[self.maim.len - 1].duration;
        if (frames == 0) return null;
        if ((layer.bad or layer.encounter != model.none) and !self.moabs) power = 1;
    }
    for (adjustments) |adj| {
        const matching = adj.tags & layer.tags != 0;
        if (self.kind == .SlowModel and adj.override > 0 and matching) frames = adj.override;
        if (matching == adj.invert) continue;
        if (adj.prevent) return null;
        if (adj.reset) {
            if (self.kind == .SlowModel) power = 1 else frames = duration;
            break;
        }
        power *= adj.speed;
        frames = scaled(frames, adj.duration);
    }
    if ((self.kind == .SlowModel or self.kind == .SlowOnPopModel or self.kind == .SlowMinusAbilityDurationModel) and layer.slow_immune) power = 1;
    // ChangeStunResistance (12e5710) lists SlowMaimZomg, etc.
    // The actual non-BAD IDs are Stun:MaimZomg, Stun:MaimMoab,
    // Stun:MaimBfb and Stun:MaimDdt (154b480..154b700).
    if (self.stun and (self.maim.len == 0 or layer.bad) and layer.stun_scale != 1)
        frames = scaled(frames, layer.stun_scale);
    return .{ .speed = power, .frames = frames };
}

pub const badRejects = status_specs.badRejects;

fn scaled(frames: u32, factor: f32) u32 {
    return @intFromFloat(@min(2147483648, @as(f32, @floatFromInt(frames)) * factor));
}

pub const Active = status_specs.Active;
pub const grow_block = status_specs.grow_block;

pub fn growthZone(world: *World, b: *Bloon, inside: bool) !void {
    if (inside == b.zone_blocks_growth) return;
    if (inside) {
        // Zoned<Bloon>.BehaviorCreated adds its own timed slot even
        // when CopyMutatorsFrom already supplied the same mutator.
        const effects = try world.alloc.alloc(Active, b.effects.len + 1);
        @memcpy(effects[0..b.effects.len], b.effects);
        insertMutation(world.data.effects, effects, b.effects.len, .{
            .spec = world.mutators.grow_block,
            .weapon = model.none,
            .start = b.elapsed,
            .expires = model.none,
            .layers = 0,
            .due = null,
        });
        b.effects = effects;
        b.growth_blocked = true;
    } else {
        // RemoveMutator (1277250) stops after the first identity match.
        for (b.effects, 0..) |e, i| {
            if (e.weapon != model.none or e.spec != world.mutators.grow_block) continue;
            const kept = try world.alloc.alloc(Active, b.effects.len - 1);
            @memcpy(kept[0..i], b.effects[0..i]);
            @memcpy(kept[i..], b.effects[i + 1 ..]);
            b.effects = kept;
            refresh(b, world);
            break;
        }
    }
    b.zone_blocks_growth = inside;
}

const Registration = status_specs.Registration;

// A prior callback can replace the host layer, transfer the timer to
// another mutator or remove the delegate entirely.
pub fn runTimed(world: *World, index: usize, order: u64) !void {
    const b = &world.bloons.items[index];
    if (b.hp == 0 or b.psi != null or b.knock != null) return;
    for (b.effects, 0..) |effect, i| {
        if (effect.registration.order != order) continue;
        const spec = world.data.effects[effect.spec];
        if (b.invulnerable and spec.event != .ProjectileOverTimeModel) return;
        // CheckTick (1323da0, 135db00) samples this delegate's live clock.
        const due = effect.due orelse return;
        if (due > world.clock) return;
        const updated = try world.alloc.dupe(Active, b.effects);
        updated[i].due = world.clock +| spec.interval;
        b.effects = updated;
        if (spec.event == .ProjectileOverTimeModel) {
            try emitTimed(world, b, effect);
        } else try deal(world, index, effect);
        return;
    }
}

fn matches(value: []const u8, key: []const u8) bool {
    return std.mem.startsWith(u8, value, key) and (value.len == key.len or value[key.len] == ':');
}

fn intrinsic(b: *const Bloon, world: *const World, name: []const u8) bool {
    if (b.sky.len != 0 and b.sky[0].has(world.clock, name)) return true;
    return (b.trojan != 0 and std.mem.eql(u8, name, "StripChildren")) or
        (b.trance != null and std.mem.eql(u8, name, "Trance")) or
        (b.wind_step != 0 and std.mem.eql(u8, name, "Wind")) or
        (b.held_by != model.none and std.mem.eql(u8, name, "chipping_mutator"));
}

pub fn has(b: *const Bloon, world: *const World, name: []const u8) bool {
    if (intrinsic(b, world, name)) return true;
    // IsMutatedBy (1276b20) compares mutation IDs and split prefixes.
    // CryoIce sets the frozen property without acquiring the "Ice" ID.
    for (b.effects) |e| if (matches(world.data.effects[e.spec].name, name)) return true;
    return false;
}

// Mutable.GetMutatorsByKey (1276510) tests a case-sensitive substring.
// IsMutatedBy callers still need the ID and prefix rules in has().
pub fn hasKey(b: *const Bloon, world: *const World, key: []const u8) bool {
    if (key.len == 0) return false;
    for (b.effects) |e| {
        const spec = &world.data.effects[e.spec];
        if (std.mem.find(u8, spec.name, key) == null) continue;
        // DamageModifierForBloonState.IsCheckPassed (fd8f20) also
        // requires WasModelMutated (1271560) on the current layer.
        if (spec.kind == .SlowModel and spec.adjustments.len != 0 and resolve(spec, world.data.layers[b.layer], spec.frames) == null) continue;
        return true;
    }
    return intrinsic(b, world, key);
}

// FreezeModel.Mutator.Mutate (1537f40) writes an absolute speed. On
// blimps it only writes when the configured speed is below the threshold.
fn freezeSpeed(layer: model.Layer, spec: *const Spec, current: ?f32) ?f32 {
    if (!layer.moab) return spec.speed;
    if (layer.is_boss and std.mem.startsWith(u8, spec.name, "IceParagon"))
        return (current orelse layer.speed) * 0.5;
    const floor: f32 = switch (layer.kind) {
        .Moab, .Bfb, .Ddt => 5,
        .Zomg, .Bad => 2.25,
        else => return current,
    };
    return if (spec.speed < floor) floor else current;
}

// Bloon.UpdatedModel (12f6220) carries the remaining health fraction
// across a model replacement, rounding down after the f32 multiplication.
// Tombstone clones have their own base speed and no previous round HP.
pub fn replaceRoundClone(b: *Bloon, world: *World) void {
    const clone = world.boss.cloned_speed.get(b.id) orelse return;
    const maximum = clone.previous_hp orelse return;
    _ = world.boss.cloned_speed.remove(b.id);
    if (clone.layer != b.layer) return;
    const hp = world.data.layers[b.layer].hp;
    if (maximum != hp and maximum != 0) {
        const ratio = @as(f32, @floatFromInt(b.hp)) / @as(f32, @floatFromInt(maximum));
        b.hp = @intFromFloat(ratio * @as(f32, @floatFromInt(hp)));
    }
    refresh(b, world);
}

pub fn refresh(b: *Bloon, world: *const World) void {
    var layer = world.data.layers[b.layer];
    if (world.boss.cloned_speed.get(b.id)) |clone| {
        if (clone.layer == b.layer) layer.speed = clone.speed;
    }
    applyMutations(b, layer, world.data.effects, world.mutators.last_unique);
    if (b.speed == null and layer.speed != world.data.layers[b.layer].speed) b.speed = layer.speed;
}

// RemoveExpiredMutators (1277070) drops the whole expired cohort before
// ApplyMutation (12758b0) walks the remaining timers in priority order.
// A unique mutator claims its ID only once in each such walk.
fn applyMutations(b: *Bloon, layer: model.Layer, specs: []const Spec, last_unique: []const bool) void {
    b.frozen = false;
    b.strip = 0;
    b.glue = 0;
    b.bonus = 0;
    b.cold_bonus = 0;
    b.tags = 0;
    b.growth_blocked = false;
    b.speed = null;
    entries: for (b.effects, 0..) |e, i| {
        const spec = &specs[e.spec];
        // ApplyMutation (12758b0) checks later sorted slots for a
        // lastAppliesFirst limiter. Both non-cascading timers survive.
        if (e.spec < last_unique.len and last_unique[e.spec]) {
            for (b.effects[i + 1 ..]) |later| {
                if (std.mem.eql(u8, specs[later.spec].name, spec.name)) continue :entries;
            }
        } else if (spec.kind == .FreezeModel or spec.kind == .ChilledModel or spec.unique) {
            for (b.effects[0..i]) |prev| {
                const old = &specs[prev.spec];
                if (!std.mem.eql(u8, old.name, spec.name)) continue;
                // SlowMutator.Mutate (154c560) returns false for a
                // tag-adjusted multiplier of one. Keep its timer but
                // allow the next glue to supply the movement penalty.
                if (old.kind == .SlowModel and old.glue != 0 and old.adjustments.len != 0) {
                    const slow = resolve(old, layer, old.frames) orelse continue;
                    if (slow.speed >= 1) continue;
                }
                continue :entries;
            }
        }
        // A chill added to an already frozen target can outlive the
        // freeze, but does not lower that freeze's speed floor.
        if (spec.kind == .ChilledModel and b.frozen) {
            for (b.effects[0..i]) |prev| {
                if (specs[prev.spec].kind == .FreezeModel and prev.start < e.start) continue :entries;
            }
        }
        // SlowForBloon.Collide (1003db0) shares the projectile's tag
        // modifiers with Slow. PCAT 117 stores them on the base slow.
        var adjustments = spec.adjustments;
        if (spec.kind == .SlowForBloonModel and adjustments.len == 0) {
            for (b.effects) |other| {
                const base = &specs[other.spec];
                if (other.weapon != e.weapon or base.kind != .SlowModel or std.mem.find(u8, spec.name, base.name) == null) continue;
                adjustments = base.adjustments;
                break;
            }
        }
        const resolved = resolveAdjusted(spec, layer, spec.frames, adjustments) orelse continue;
        if (spec.kind == .FreezeModel) b.frozen = true;
        b.strip |= spec.strip;
        b.glue = @max(b.glue, spec.glue);
        b.bonus += spec.bonus;
        b.cold_bonus += spec.cold_bonus;
        b.tags |= spec.tag;
        b.growth_blocked = b.growth_blocked or spec.block_growth;
        if (spec.kind == .FreezeModel) {
            b.speed = freezeSpeed(layer, spec, b.speed);
        } else if (spec.knockback) |k| {
            // KnockbackMutator.Mutate (153f100) subtracts the absolute
            // loss, including when another effect reversed the direction.
            const speed = b.speed orelse layer.speed;
            b.speed = speed - @abs(k[if (layer.moab) @as(usize, 2) else @intFromBool(layer.heavy)] * speed);
        } else if (resolved.speed != 1) b.speed = (b.speed orelse layer.speed) * resolved.speed;
    }
}

pub fn attach(world: *World, b: *Bloon, id: u32, slot: u32, age: u32) !void {
    return attachWithBonus(world, b, id, slot, age, 0);
}

pub fn attachFromShot(world: *World, b: *Bloon, id: u32, slot: u32, age: u32, a: *const model.Attack) !void {
    return attachAfterShot(world, b, id, slot, age, a, false);
}

pub fn attachAfterShot(world: *World, b: *Bloon, id: u32, slot: u32, age: u32, a: *const model.Attack, sibling: bool) !void {
    const spec = &world.data.effects[id];
    if (spec.kind == .FreezeModel) {
        // Freeze.Collide (fe4020) checks the damage mask again after
        // Damage.Collide. A rainbow can have split into immune zebras.
        if (!sibling and b.properties(world.data.layers[b.layer]) & a.immune != 0) return;
        return applyFor(world, b, id, slot, scaled(spec.frames, a.value(.freeze_scale)), sibling);
    }
    return attachWithBonus(world, b, id, slot, age, a.value(.knockback_bonus));
}

pub fn attachWithBonus(world: *World, b: *Bloon, id: u32, slot: u32, age: u32, knockback: u32) !void {
    const spec = world.data.effects[id];
    // SlowMinusAbilityDuration.GetLifespanFrames (10045e0) subtracts
    // time since the cast, including the wait before a projectile fires.
    const duration = if (spec.kind == .SlowMinusAbilityDurationModel) blk: {
        const activation = world.data.weapons[slot].activation orelse break :blk spec.frames -| age;
        break :blk spec.frames -| (world.clock -| activation.start);
    } else if (spec.knockback != null) spec.frames +| knockback else spec.frames;
    try attachFor(world, b, id, slot, duration);
}

fn priority(spec: *const Spec) u8 {
    return switch (spec.kind) {
        .FreezeModel => 5,
        // get_mutator (1508030) sets the model priority after the
        // BehaviorMutator constructor. DamageBoost has priority zero.
        .AddBonusDamagePerHitToBloonModel => 0,
        else => 1,
    };
}

// Mutable.SortMutators (1277880) compares priority. SortedListLite
// inserts on the first equal midpoint, including during a copy. The
// Slow and AddBehaviorToBloon constructors both use priority one.
fn insertMutation(specs: []const Spec, effects: []Active, len: usize, entry: Active) void {
    const rank = priority(&specs[entry.spec]);
    var lo: usize = 0;
    var hi = len;
    const middle = while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const old = priority(&specs[effects[mid].spec]);
        if (old == rank) break mid;
        if (old < rank) hi = mid else if (mid == lo) break hi else lo = mid;
    } else lo;
    std.mem.copyBackwards(Active, effects[middle + 1 .. len + 1], effects[middle..len]);
    effects[middle] = entry;
    // DepleteMutatorsForNumLayers (12f0aa0) consumes the oldest
    // charge (12f48c0), but RemoveMutator (1277250) removes the first
    // timer with the same model identity in priority order.
    if (specs[entry.spec].kind == .SlowOnPopModel) {
        for (effects[middle + 1 .. len + 1]) |*old| {
            if (old.spec != entry.spec or old.weapon != entry.weapon or old.start >= entry.start) continue;
            std.mem.swap(u32, &old.layers, &effects[middle].layers);
            break;
        }
    }
}

// Mutable.ApplyMutation (12758b0) checks stack limits after sorting.
// A unique DoT can occupy several timed slots with different expiry
// frames. Only one of those slots supplies the behavior on the entity.
fn earlierDot(effects: []const Active, specs: []const Spec, index: usize) ?usize {
    const spec = &specs[effects[index].spec];
    for (effects[0..index], 0..) |other, i| {
        const old = &specs[other.spec];
        if (periodicDamage(old.*) and std.mem.eql(u8, old.name, spec.name)) return i;
    }
    return null;
}

// Bloon.IsBloonValidForPushback (12f28a0) also checks the first
// on-map PathSegment centre (12ac690), before the bloon display offset.
pub fn pastEntrance(path: *const track.Path, cache: track.Cache, distance: f32) bool {
    if (path.spawn == -1) return true;
    var start: f32 = 0;
    while (start < path.length) : (start += 7) {
        const center = path.midpoint(start);
        const point = path.pathPoint(cache, center);
        if (@abs(point.x) <= 150 and @abs(point.y) <= 116) return distance >= center + 10;
    }
    return true;
}

pub fn attachFor(world: *World, b: *Bloon, id: u32, slot: u32, duration: u32) !void {
    return applyFor(world, b, id, slot, duration, false);
}

// AddMutator (12eec30) forwards the timer to freshly split children.
// AddMutatorForNumLayers (12ee900) charges only the original host.
fn applyFor(world: *World, b: *Bloon, id: u32, slot: u32, duration: u32, forwarded: bool) !void {
    const spec = &world.data.effects[id];
    const layer = world.data.layers[b.layer];
    if (spec.knockback != null) {
        if (!@import("bloon.zig").canPush(b, world, layer)) return;
        if (!pastEntrance(&world.data.paths[b.path], world.caches[b.path], b.distance)) return;
    }
    // BloonSlap.Collide (fae230) clears the ordinary stun before reversing motion.
    if (spec.kind == .BloonSlapModel) try clear(world, b, &.{"Stun:Normal"});
    if (spec.no_refresh and has(b, world, spec.name)) return;
    // FilterGlueLevel (f2fb40) gates the attack or projectile. A global
    // ability with no such filter can still refresh a stronger slow.
    if (!eval.allows(spec.filter, layer, b, world)) return;
    if (duration == 0) return;
    // Slow.Collide (1004cf0) installs the timer even when a tag
    // prevents mutation. A later layer can accept the same slow.
    const resolved = resolve(spec, layer, duration) orelse blk: {
        if (spec.kind != .SlowModel or spec.adjustments.len == 0) return;
        break :blk resolveAdjusted(spec, layer, duration, &.{}) orelse return;
    };
    // Hex.Initialise (1352d90) registers on the first simulation
    // tick after the cast. Process (1353270) measures from that tick.
    const start = if (spec.hex > 0) world.clock +| 1 else b.elapsed;
    // Mutable.AddMutator (1275420) resets the first matching timer to
    // its original length. A cascading hit does not replace the payload,
    // add a slot or restart the periodic damage clock.
    // PCAT 117 omits the cascade flag on AddBonusDamagePerHit.
    // Glue's DamageBoost passes it to AddMutatorForNumLayers (fa8740).
    const boost = spec.kind == .AddBonusDamagePerHitToBloonModel and std.mem.eql(u8, spec.name, "DamageBoost");
    if (spec.cascade or boost) {
        for (b.effects, 0..) |old, i| {
            if (!std.mem.eql(u8, world.data.effects[old.spec].name, spec.name)) continue;
            // Bloon.AddMutator (12eec30) restores the original layer
            // charge (12f49a0) even if the timer needs no extension.
            const layers = world.targets.charges.reset(world, b.id, id, old.layers) orelse
                if (forwarded and old.layers == 0) old.layers else world.data.effects[old.spec].layers;
            const extend = old.expires -| start < resolved.frames;
            if (extend or old.layers != layers) {
                const updated = try world.alloc.dupe(Active, b.effects);
                updated[i].layers = layers;
                if (extend) {
                    updated[i].expires = start +| (old.expires -| old.start);
                    updated[i].start = start;
                }
                b.effects = updated;
            }
            return;
        }
    }
    // DamageOverTime and ProjectileOverTime (1324130, 135e330) use roundTime.
    // A new delegate waits for the next process pass, but an immediate
    // DOT starts with lastTick = -999999999 (1324130). PostDegrade
    // (13242c0) can copy it to a live delegate or OnDestroy (1324270)
    // can check it before that pass.
    const periodic = periodicDamage(spec.*);
    const scheduled = periodic or spec.event == .ProjectileOverTimeModel;
    var registration = Registration{};
    const base = if (scheduled) world.clock else start;
    var due: ?u32 = if (spec.interval == 0) null else if (spec.immediate) base +| @as(u32, @intFromBool(scheduled and !periodic)) else base +| spec.delay +| spec.interval;
    const effects = try world.alloc.alloc(Active, b.effects.len + 1);
    var len: usize = 0;
    for (b.effects) |e| {
        const old = world.data.effects[e.spec];
        // Ice's ordinary freeze supersedes a tagged ability freeze.
        if (spec.kind == .FreezeModel and old.kind == .FreezeModel and
            std.mem.endsWith(u8, old.name, ":Ice") and std.mem.startsWith(u8, spec.name, "Ice:")) continue;
        if (std.mem.eql(u8, old.name, spec.name)) {
            // Non-cascading effects insert a separate timer (1275420).
            // Even unique buffs affect the sorted position of the next
            // glue level checked by FilterGlueLevel (f2fb40).
            if (spec.kind == .SlowOnPopModel or spec.kind == .SlowModel or
                spec.kind == .RemoveDamageTypeModifierModel or
                (spec.kind == .FreezeModel and old.kind == .FreezeModel))
            {
                effects[len] = e;
                len += 1;
                continue;
            }
            const same_timer = spec.event == .ProjectileOverTimeModel and old.event == spec.event;
            const same_dot = periodic and periodicDamage(old);
            if ((same_timer or same_dot) and e.due != null) {
                registration = e.registration;
                // UpdatedModel preserves lastTick on non-immediate refresh.
                if (!spec.immediate and spec.interval != 0) due = (e.due.? -| old.interval) +| spec.interval;
            }
            if (same_dot and !spec.immediate and spec.interval != 0) {
                // AddBehaviorToBloon.Collide (fa6400) forwards cascadeMutators
                // separately from uniqueness. Non-cascading applications
                // insert another TimedMutator even on a subsequent frame.
                if (spec.unique) {
                    effects[len] = e;
                    len += 1;
                }
            }
            continue;
        }
        effects[len] = e;
        len += 1;
    }
    if (scheduled and registration.order == 0) registration = .{ .order = try world.process_list.registerEffect(b.id) };
    // BloonSlap.Collide (fae230) and RemoveDamageTypeModifier.Collide
    // (ffc3d0) call AddMutator, without a layer charge to deplete.
    const reset = if (spec.cascade) world.targets.charges.reset(world, b.id, id, null) else null;
    const charges = reset orelse if (forwarded or spec.kind == .RemoveDamageTypeModifierModel or spec.kind == .BloonSlapModel) 0 else spec.layers;
    insertMutation(world.data.effects, effects, len, .{ .registration = registration, .spec = id, .weapon = slot, .expires = start +| resolved.frames, .layers = charges, .due = due, .start = start });
    if (periodic) {
        for (effects[0 .. len + 1], 0..) |*e, i| {
            if (periodicDamage(world.data.effects[e.spec]) and earlierDot(effects, world.data.effects, i) != null) {
                e.registration = .{};
                e.due = null;
            }
        }
    }
    b.effects = effects[0 .. len + 1];
    if (spec.haunt) |rule| if (world.corvus) |*manager| manager.attach(layer, rule);
    refresh(b, world);
    if (spec.event == .CarryProjectileModel) try emitCarry(world, b, id, slot, b.elapsed);
}

// CarryProjectile.Attatched (13203a0) emits once per host, including
// newly published siblings after SpawnChildren positions them.
pub fn emitCarry(world: *World, b: *const Bloon, id: u32, slot: u32, start: u32) !void {
    const request = Emission{
        .attack = world.data.effects[id].payload,
        .weapon = slot,
        .pos = b.pos,
        .height = geometry.height(b, world),
        .previous = &.{b.id},
        .carrier = .{ .host = b.id, .spec = id, .start = start },
    };
    try request.release(world);
}

// ProjectileOverTime.Process (135e720) samples the host at callback time.
fn emitTimed(world: *World, b: *const Bloon, e: Active) !void {
    const spec = world.data.effects[e.spec];
    const request = Emission{ .attack = spec.payload, .weapon = e.weapon, .pos = b.pos, .height = geometry.height(b, world), .previous = if (spec.self_hit) &.{} else &.{b.id} };
    try request.release(world);
}

// OnDestroy (135e540) forces the deadline only when emitOnDestroy is set.
fn finishTimed(world: *World, b: *const Bloon, e: Active) !void {
    if (world.data.effects[e.spec].emit_on_destroy or (e.due != null and e.due.? <= world.clock))
        try emitTimed(world, b, e);
}

pub fn popped(world: *World, b: *const Bloon, first: bool) !void {
    // PreDegrade runs once before any OnDestroy callbacks, regardless
    // of the insertion order of the two behaviors.
    for ([_]bool{ true, false }) |pre| {
        if (pre and !first) continue;
        for (b.effects) |e| {
            const spec = &world.data.effects[e.spec];
            if (pre != (spec.event == .EmitOnPopModel)) continue;
            // EmitOnDestroy.Emit (132b180) and EmitOnPop.PreDegrade (132bef0)
            // read the full transform before the outgoing layer is replaced.
            var request = Emission{ .attack = spec.payload, .weapon = e.weapon, .pos = b.pos, .height = geometry.height(b, world) };
            switch (spec.event) {
                .ProjectileOverTimeModel => {
                    if (world.data.layers[b.layer].children.len == 0) try finishTimed(world, b, e);
                    continue;
                },
                .UnstableConcoctionSplashModel => {
                    request.attack = spec.unstable[b.layer];
                    request.previous = &.{b.id};
                },
                .EmitOnPopModel, .EmitOnDestroyModel => {
                    if (spec.ignore_frame and b.elapsed == e.start) continue;
                    request.previous = &.{b.id};
                    if (spec.event == .EmitOnDestroyModel and world.data.layers[b.layer].children.len > 0 and e.layers > 1) continue;
                },
                else => continue,
            }
            try request.release(world);
        }
    }
}

fn unnamedZone(world: *const World, effect: u32) bool {
    for (world.data.forests) |setup| for (setup.areas) |area| {
        if (area.effect == effect) return !area.on_screen;
    };
    return false;
}

pub fn degrade(world: *World, b: *Bloon, moab: bool, sibling: bool) !void {
    const before = b.effects.len;
    if (!sibling) try world.targets.charges.deplete(world.alloc, b);
    if (b.effects.len == 0) {
        if (before != 0) refresh(b, world);
        return;
    }
    // The outgoing state may still reference this slice during finishSplit.
    // Dropping a single exhausted mutation needs no replacement allocation.
    if (b.effects.len == 1 and b.effects[0].layers == 1) {
        b.effects = &.{};
        refresh(b, world);
        return;
    }
    const effects = try world.alloc.alloc(Active, b.effects.len);
    var len: usize = 0;
    for (b.effects) |e| {
        const spec = &world.data.effects[e.spec];
        if (e.layers == 1 or moab and !spec.retain or sibling and spec.dont_copy) continue;
        // A forwarded freeze has no local layer counter (12eec30).
        // Keep the existing terminal-layer release for CryoIce.
        if (spec.kind == .FreezeModel and spec.layers > 0 and e.layers == 0 and
            world.data.layers[b.layer].children.len == 0 and matches(spec.name, "CryoIce")) continue;
        effects[len] = e;
        // InitialiseZone (10463c0) uses the model name for the unnamed
        // middle zone. It is absent from the retain list (130bfb0)
        // applied by RemoveAllMutators (12f46c0) on MOAB degradation.
        if (moab and matches(spec.name, "SpiritOfTheForestMedium") and unnamedZone(world, e.spec)) {
            if (!sibling) @import("../towers/forest.zig").remove(world, b.id, e.spec);
            continue;
        }
        // Mutable.CopyMutatorsFrom (1275fb0) passes the remaining
        // timer to AddMutator. A later cascade restores that duration
        // (1275420), independently of charge resets (12f49a0) and
        // DamageOverTime.PostDegrade's inherited lastTick (13242c0).
        if (sibling and (spec.kind == .FreezeModel or spec.cascade) and spec.hex == 0) effects[len].start = b.elapsed;
        if (e.layers != model.none) effects[len].layers -|= 1;
        len += 1;
    }
    b.effects = effects[0..len];
    refresh(b, world);
}

// A damage task can pass through several intermediate layers. Only the
// published survivors have entities on which to install new delegates.
pub fn publish(world: *World, b: *Bloon, sibling: bool) !void {
    try publishFrom(world, b, sibling, model.none);
}

pub fn publishFrom(world: *World, b: *Bloon, sibling: bool, source: u32) !void {
    if (sibling) b.zone_blocks_growth = false;
    // FreezeImmunityRemoval.PostDegrade (132c950) rechecks the
    // surviving children against the freeze's damage mask.
    if (b.frozen and b.hp != 0) {
        for (b.effects) |e| {
            const spec = &world.data.effects[e.spec];
            if (spec.kind != .FreezeModel or !matches(spec.name, "Ice")) continue;
            const a = world.attack(world.data.weapons[e.weapon].attack);
            if (b.properties(world.data.layers[b.layer]) & a.immune != 0) {
                try clear(world, b, &.{ "Permafrost", "SharpImunity", "Shards", "Ice" });
                // The original object stays in the zone but loses its
                // Ice mutator. Newly created siblings enter separately.
                if (world.process_list.slow_zones.get(b.id)) |entries| {
                    for (entries.items) |*entry| {
                        if (entry.zone.group & world.targets.arctic_zones != 0) entry.cleared = true;
                    }
                }
                break;
            }
        }
    }
    if (b.effects.len == 0 or b.hp == 0) return;
    var last_order: u64 = 0;
    var last_tick: ?u32 = null;
    for (b.effects) |e| {
        const spec = &world.data.effects[e.spec];
        if (periodicDamage(spec.*) and e.due != null and e.registration.order >= last_order) {
            last_order = e.registration.order;
            if (e.due) |due| last_tick = due -| spec.interval;
        }
    }
    if (last_tick == null and (!sibling or b.effects.len == 0 or
        (b.effects.len == 1 and world.data.effects[b.effects[0].spec].event != .ProjectileOverTimeModel))) return;
    const effects = try world.alloc.alloc(Active, b.effects.len);
    if (sibling) {
        for (b.effects, 0..) |e, i| insertMutation(world.data.effects, effects, i, e);
    } else @memcpy(effects, b.effects);
    // Mutable.CopyMutatorsFrom (1275fb0) applies the new list once,
    // after all insertions. Existing delegates keep their process slots.
    const wind = if (sibling and world.forests.len != 0) try @import("../towers/forest.zig").copyOrder(world, b, effects, source) else 0;
    var first_dot: ?usize = null;
    for (effects, 0..) |*e, i| {
        const spec = &world.data.effects[e.spec];
        const projectile = spec.event == .ProjectileOverTimeModel;
        if (!periodicDamage(spec.*) and !projectile) continue;
        if (sibling) {
            if (!projectile and earlierDot(effects, world.data.effects, i) != null) {
                e.registration = .{};
                e.due = null;
                continue;
            }
            // CopyMutatorsFrom (1275fb0) passes the remaining lifetime to
            // AddMutator (1275420). A later cascade resets to that duration.
            if (spec.cascade) e.start = b.elapsed;
            e.registration = .{ .order = try world.process_list.registerCopiedEffect(b.id, i < wind) };
            e.due = if (spec.immediate) world.clock +| @as(u32, @intFromBool(projectile)) else world.clock +| spec.delay +| spec.interval;
        }
        if (projectile or e.due == null) continue;
        if (first_dot == null or e.registration.order < effects[first_dot.?].registration.order) first_dot = i;
    }
    // SpawnChildren.CreatedChildren (1362320) includes the original
    // bloon. Each PostDegrade (13242c0) writes to GetBehavior on every
    // survivor, so the last source clock wins on the first delegate.
    if (first_dot) |i| if (last_tick) |tick| {
        effects[i].due = tick +| world.data.effects[effects[i].spec].interval;
    };
    b.effects = effects;
    if (sibling) refresh(b, world);
}

fn periodicDamage(spec: Spec) bool {
    return spec.dot != model.none and spec.hex == 0;
}

pub const Phase = enum { combat, before_move, dot_expiry };

fn phaseOf(spec: Spec) Phase {
    // SlowMaimMoab.Collide (1004220) adds a timed mutator. ProcessMute
    // (1276ef0) consumes the current round tick before applying movement.
    // Slow.Collide (1004cf0) and Freeze.Collide (fe4020) both use
    // AddMutatorForNumLayers (12ee900) with the same round clock,
    // including the tick of application.
    // SlowOnPop.Collide (1004b20) delegates to Slow.Collide after WillPopBloon.
    if (spec.maim.len != 0 or spec.kind == .SlowModel or spec.kind == .SlowOnPopModel or spec.kind == .SlowMinusAbilityDurationModel or spec.kind == .SlowForBloonModel or spec.kind == .FreezeModel or spec.kind == .ChilledModel or spec.knockback != null or
        spec.event == .CarryProjectileModel or spec.event == .ProjectileOverTimeModel) return .before_move;
    // DamageOverTime.Process (1324450) checks the surviving layer.
    return if (periodicDamage(spec)) .dot_expiry else .combat;
}

pub fn update(world: *World, index: usize, elapsed: u32, comptime phase: Phase) !void {
    const dot_expiry = phase == .dot_expiry;
    const b = &world.bloons.items[index];
    if (b.hp == 0 or b.effects.len == 0) return;
    const previous = b.effects;
    for (previous) |*e| {
        const spec = &world.data.effects[e.spec];
        const now = if (spec.hex > 0) world.clock else elapsed;
        // Most timers are neither due nor expiring. Classify by phase
        // only when this tick can actually change the mutation list.
        if (e.expires > now and (dot_expiry or e.due == null or e.due.? > now)) continue;
        if (phaseOf(spec.*) == phase) break;
    } else return;
    var count: usize = 0;
    const next = try world.alloc.alloc(Active, previous.len);
    for (previous) |e| {
        const spec = &world.data.effects[e.spec];
        if (phaseOf(spec.*) != phase) {
            next[count] = e;
            count += 1;
            continue;
        }
        const now = if (spec.hex > 0) world.clock else elapsed;
        if (e.expires <= now) {
            if (spec.event == .ProjectileOverTimeModel) try finishTimed(world, b, e);
            continue;
        }
        next[count] = e;
        if (!dot_expiry and spec.event != .ProjectileOverTimeModel and e.due != null and e.due.? <= now) next[count].due = now +| spec.interval;
        count += 1;
    }
    b.effects = next[0..count];
    if (count != previous.len) {
        refresh(b, world);
        if (b.sky.len != 0) try @import("../towers/sky.zig").applyWind(world, b);
    }
    // DamageOverTime.OnDestroy checks the final due tick even when the
    // mutator is expiring. Keep the original list across child creation.
    for ([_]bool{ true, false }) |expired| entries: for (previous) |e| {
        if (world.data.effects[e.spec].event == .ProjectileOverTimeModel or phaseOf(world.data.effects[e.spec]) != phase) continue;
        const now = if (world.data.effects[e.spec].hex > 0) world.clock else elapsed;
        if ((e.expires <= now) != expired) continue;
        const due = e.due orelse continue;
        // Removing the first timed slot need not remove its behavior.
        // The remaining application inherits the original process slot
        // and lastTick. In particular there is no OnDestroy tick here.
        if (dot_expiry and expired) {
            const name = world.data.effects[e.spec].name;
            for (next[0..count]) |*other| {
                if (!std.mem.eql(u8, world.data.effects[other.spec].name, name)) continue;
                other.registration = e.registration;
                other.due = due;
                continue :entries;
            }
        }
        if (dot_expiry and !expired) continue;
        if (due > (if (dot_expiry) world.clock else now)) continue;
        const live = &world.bloons.items[index];
        if (live.hp == 0 or live.invulnerable) break;
        const spec = &world.data.effects[e.spec];
        if (spec.dot == model.none) continue;
        if (spec.hex > 0 and e.expires <= now) continue;
        try deal(world, index, e);
    };
}

// SpawnChildren (1362320) removes mutators before UpdateRootModel.
// OnDestroy (1324270) calls CheckTick on that outgoing model. The
// damage task itself runs after the current split has been published.
pub fn finishRemoved(world: *World, index: usize, outgoing: *const Bloon) anyerror!void {
    try finishSplit(world, index, outgoing, world.bloons.items.len);
    // Bloon.UpdatedModel (12f6220) saves the maximum before
    // AddBehaviorsOrUpdateModels (12735f0). A removed DOT can split
    // the actor inside OnDestroy (1324270). The outer update rescales
    // the surviving root again, using the old maximum. A live actor
    // with zero health uses the same representation as a revived one.
    const live = &world.bloons.items[index];
    const old = world.data.layers[outgoing.layer].hp;
    const current = world.data.layers[live.layer].hp;
    if (live.hp != 0 and old != 0 and old != current) {
        const ratio = @as(f32, @floatFromInt(live.health())) / @as(f32, @floatFromInt(old));
        const hp: u32 = @intFromFloat(ratio * @as(f32, @floatFromInt(current)));
        live.revived = hp == 0;
        live.hp = @max(1, hp);
    }
}

pub fn finishSplit(world: *World, index: usize, outgoing: *const Bloon, first_child: usize) anyerror!void {
    const survivors = world.bloons.items[index].effects;
    for (outgoing.effects) |e| {
        if (e.registration.order == 0) continue;
        for (survivors) |kept| {
            if (kept.registration.order == e.registration.order) break;
        } else {
            if (world.data.effects[e.spec].event == .ProjectileOverTimeModel) {
                // OnDestroy (135e540) emits against the outgoing layer.
                // CreatedChildren (1362320) inherits its exclusion even though
                // we publish the siblings before running this callback.
                const start = world.created.items.len;
                try finishTimed(world, outgoing, e);
                for (world.created.items[start..]) |*shot| if (shot.hasHit(outgoing.id)) {
                    for (world.bloons.items[first_child..]) |child| try shot.remember(world.alloc, child.id);
                };
                continue;
            }
            if (e.due == null or e.due.? > world.clock) continue;
            if (world.bloons.items[index].hp == 0) return;
            const dot = world.data.effects[e.spec].dot;
            const points = eval.damageAgainst(world.attack(dot), outgoing, world);
            if (points != 0) try damage.degrade(world, null, index, dot, e.weapon, points + outgoing.bonus, &.{});
        }
    }
}

fn deal(world: *World, index: usize, e: Active) !void {
    const live = &world.bloons.items[index];
    const spec = &world.data.effects[e.spec];
    const payload = world.attack(spec.dot);
    const layer = world.data.layers[live.layer];
    if (live.properties(layer) & payload.immune != 0) return;
    const points = if (spec.hex > 0) @import("../towers/heroes/hex.zig").points(layer, spec.hex) else eval.damageAgainst(payload, live, world);
    if (points > 0) try damage.degrade(world, null, index, spec.dot, e.weapon, points + live.bonus, &.{});
}

pub fn clear(world: *World, b: *Bloon, keys: []const []const u8) !void {
    if (keys.len == 0 or b.effects.len == 0) return;
    var kept: ?[]Active = null;
    var count: usize = 0;
    effects: for (b.effects, 0..) |e, i| {
        const spec = &world.data.effects[e.spec];
        // Mutable.RemoveMutatorsByKeys (1277730) uses String.Contains,
        // so CorrosiveDot also removes Glue:CorrosiveDot.
        for (keys) |name| if (std.mem.find(u8, spec.name, name) != null) {
            if (kept == null) {
                kept = try world.alloc.alloc(Active, b.effects.len - 1);
                @memcpy(kept.?[0..i], b.effects[0..i]);
            }
            continue :effects;
        };
        if (kept) |items| items[count] = e;
        count += 1;
    }
    if (kept) |items| b.effects = items[0..count];
    refresh(b, world);
}

fn mutationWorld(alloc: std.mem.Allocator) !World {
    const child = model.Layer{ .hp = 1, .step = 2, .speed = 120, .radius = 5, .danger = 1, .cash = 1, .leak = 1, .properties = 0, .camo = false, .moab = false, .distribute = true, .grow_frames = 180 };
    var parent = child;
    parent.step = 1;
    parent.below = 2;
    parent.children = &.{ 1, 1 };
    return World.initPrepared(alloc, .{
        .tick = 100,
        .clock = 100,
        .lives = 1,
        .shield = 0,
        .cash = 0,
        .next_bloon = 2,
        .next_shot = 1,
        .paths = &.{.{ .length = 100, .spawn = 0, .leak = 100, .segments = &.{.{ 0, 0, 1, 0, 100 }} }},
        .layers = try alloc.dupe(model.Layer, &.{ parent, child }),
        .effects = &.{},
        .attacks = &.{.{ .step = 1, .lifetime = 30, .damage = 1, .pierce = 1, .radius = 1, .period = 30, .reach = 10, .camo = false, .sees_camo = false }},
        .weapons = &.{.{ .owner = 1, .attack = 0, .pos = .{}, .mode = .First, .income = 1, .ready = 999 }},
        .firing = 1,
        .schedule = &.{},
        .shots = &.{},
        .bloons = &.{.{ .id = 1, .path = 0, .layer = 0, .hp = 1, .pos = .{ .x = 40 }, .distance = 40 }},
    }, &.{.{ .count = 0, .height_count = 0, .heights = null, .points = &.{} }});
}

const mutation_shot = @import("../combat/projectile.zig").Shot{ .id = 1, .weapon = 0, .attack = 0, .pos = .{}, .dir = .{ .x = 1 }, .ttl = 1, .pierce = 1, .height = 0, .step = 1, .radius = 1, .origin = .{} };

test "Hex counts its first interval from the first process tick after casting" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    var hex = grow_block;
    hex.name = "Hex";
    hex.hex = 0.05;
    hex.interval = 57;
    w.data.effects = &.{hex};
    const b = &w.bloons.items[0];
    b.elapsed = 20;
    try attachFor(&w, b, 0, 0, 600);
    try std.testing.expectEqual(w.clock + 58, b.effects[0].due.?);
    try std.testing.expectEqual(w.clock + 601, b.effects[0].expires);
}

test "a sibling resets a cascading freeze to the time left when it split" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    var ice = grow_block;
    ice.kind = .FreezeModel;
    ice.name = "CryoIce:Regular:Freeze";
    ice.speed = 0;
    ice.cascade = true;
    ice.layers = 4;
    w.data.effects = &.{ice};
    const b = &w.bloons.items[0];
    try attachFor(&w, b, 0, 0, 100);
    b.elapsed = 35;
    try degrade(&w, b, false, true);
    b.elapsed = 40;
    try attachFor(&w, b, 0, 0, 100);
    try std.testing.expectEqual(105, b.effects[0].expires);
    try std.testing.expectEqual(4, b.effects[0].layers);
}

test "a forwarded hit resets layer charges but preserves the copied freeze duration" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    var ice = grow_block;
    ice.kind = .FreezeModel;
    ice.name = "CryoIce:Regular:Freeze";
    ice.speed = 0;
    ice.cascade = true;
    ice.layers = 3;
    w.data.effects = &.{ice};
    const b = &w.bloons.items[0];
    try attachFor(&w, b, 0, 0, 90);
    b.elapsed = 44;
    try degrade(&w, b, false, true);
    try applyFor(&w, b, 0, 0, 90, true);
    try std.testing.expectEqual(90, b.effects[0].expires);
    try std.testing.expectEqual(3, b.effects[0].layers);
    b.elapsed = 87;
    try attachFor(&w, b, 0, 0, 90);
    try std.testing.expectEqual(133, b.effects[0].expires);
}

test "a forwarded freeze charges only the original host" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    var ice = grow_block;
    ice.kind = .FreezeModel;
    ice.name = "CryoIce:Regular:Freeze";
    ice.frames = 132;
    ice.layers = 4;
    ice.speed = 0;
    w.data.effects = &.{ice};
    // Freezing the parent must not block the timer on its sibling.
    var attack = w.data.attacks[0];
    attack.immune = 16;
    w.data.attacks = &.{attack};
    try damage.degrade(&w, null, 0, 0, 0, 1, &.{0});
    try std.testing.expectEqual(2, w.bloons.items.len);
    const main = w.bloons.items[0].effects[0];
    const other = w.bloons.items[1].effects[0];
    try std.testing.expectEqual(main.expires, other.expires);
    try std.testing.expectEqual(4, main.layers);
    try std.testing.expectEqual(0, other.layers);
    const sibling = &w.bloons.items[1];
    sibling.layer = 0;
    try degrade(&w, sibling, false, false);
    try std.testing.expect(sibling.frozen);
    sibling.layer = 1;
    try degrade(&w, sibling, false, false);
    try std.testing.expect(!sibling.frozen);
}

test "each sibling emits its own icicle at the final split position" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    var ice = grow_block;
    ice.name = "Ice:Icicles";
    ice.event = .CarryProjectileModel;
    ice.payload = 0;
    ice.layers = 4;
    w.data.effects = &.{ice};
    try attachFor(&w, &w.bloons.items[0], 0, 0, 132);
    try damage.degrade(&w, null, 0, 0, 0, 1, &.{});
    try std.testing.expectEqual(2, w.created.items.len);
    for (w.created.items, w.bloons.items) |shot, b| {
        try std.testing.expectEqual(b.id, shot.carrier.?.host);
        try std.testing.expectEqual(b.pos, shot.pos);
    }
}

test "slap keeps its knockback on both branches of a split" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    var slap = grow_block;
    slap.kind = .BloonSlapModel;
    slap.name = "Slap";
    slap.block_growth = false;
    slap.knockback = .{ 3, 3, 3 };
    slap.layers = 1;
    slap.frames = 12;
    w.data.effects = &.{slap};
    try attachFor(&w, &w.bloons.items[0], 0, 0, slap.frames);
    try damage.degrade(&w, null, 0, 0, 0, 1, &.{});
    try std.testing.expectEqual(2, w.bloons.items.len);
    for (w.bloons.items) |child| {
        try std.testing.expectEqual(1, child.effects.len);
        try std.testing.expectEqual(-240, child.speed.?);
    }
}

test "squeeze immunity counts individual turns while both children share a release tick" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    var attack = w.data.attacks[0];
    attack.setBehaviors(&.{.{ .hold = 2 }});
    w.data.attacks = &.{attack};
    var shot = mutation_shot;
    try damage.degrade(&w, &shot, 0, 0, 0, 1, &.{});
    const move = @import("bloon.zig").move;
    const children = w.bloons.items;
    try std.testing.expectEqual(2, children.len);
    _ = try move(&children[0], &w);
    w.process_list = try w.process_list.clone(w.alloc);
    w.tick += 1;
    for (children) |*child| {
        _ = try move(child, &w);
        try std.testing.expectEqual(0, child.pos.x);
    }
    try std.testing.expect(!children[0].invulnerable);
    try std.testing.expect(children[1].invulnerable);
    w.tick += 1;
    for (children) |*child| {
        _ = try move(child, &w);
        try std.testing.expect(child.pos.x > 0);
        try std.testing.expect(!child.invulnerable);
    }
    try std.testing.expectEqual(0, w.process_list.squeeze_immunity.entries.items.len);
}

test "undelayed arrows retarget on contact in the previous path order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    var attack = w.data.attacks[0];
    attack.setBehaviors(&.{.{ .bounce = .{ .distance = 50, .minimum = 0, .limit = 3, .delay = 0, .expire = true } }});
    w.data.attacks = &.{attack};
    for (2..4) |id| try w.addBloon(.{ .id = @intCast(id), .path = 0, .layer = 1, .hp = 1, .pos = .{ .x = 35 }, .distance = 35 });
    w.next_bloon = 4;
    for (w.bloons.items) |b| try w.brackets.append(w.alloc, .{ .path = b.path, .distance = b.distance });
    try w.targets.beforeFlush(w.alloc, .{ .slots = &.{ 0, 2, 1 }, .tail = 3, .end = 3 });
    var shot = mutation_shot;
    shot.pos.x = 40;
    shot.pierce = 2;
    shot.target = 1;
    shot.motion.emission_target = .{ .id = 1, .last_z = 120 };
    try damage.strike(&w, &shot, 0);
    try std.testing.expectEqual(3, shot.target);
    try std.testing.expectEqual(-1, shot.dir.x);
    try std.testing.expectEqual(null, shot.motion.bounce_due);
    try std.testing.expectEqual(3, shot.motion.emission_target.id);
    try std.testing.expectEqual(120, shot.motion.emission_target.last_z);
}

test "Psi counts the collision tick and just one branch of a split" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    var shot = mutation_shot;
    const psi = @import("../towers/heroes/psi.zig");
    const spec = psi.Spec{ .tick = 1, .damage = 1, .penalty = 0, .maximum = 360, .super = 0, .kill = 0, .resonance = model.none };
    const b = &w.bloons.items[0];
    try psi.apply(spec, &w, &shot, b);
    try std.testing.expectEqual(219, b.psi.?.end);
    try std.testing.expectEqual(250, w.cycles[0].psi_ready);
}

test "wind changes distance before movement and tracks the current layer across a clone" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    const b = &w.bloons.items[0];
    w.process_list.lock();
    try @import("../combat/impact.zig").blow(&w, b, .{ .low = 20, .high = 20, .chance = 1, .speed = 2, .constant = 0, .scale = 1, .tags = 0, .moab = false, .match = 0, .inclusive = false });
    try std.testing.expectEqual(20, b.distance);
    try std.testing.expectEqual(40, b.pos.x);
    try std.testing.expectEqual(1, w.process_list.pending.items.len);
    try w.process_list.unlock();
    b.layer = 1;
    w.process_list = try w.process_list.clone(w.alloc);
    try w.process_list.indexBloons(w.bloons.items);
    try @import("../sim/round.zig").advance(&w);
    try std.testing.expectEqual(36, w.bloons.items[0].pos.x);
}

test "seekers prefer path proxies and fall back to a wind target in the grid" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    const flight = @import("../combat/flight.zig");
    try w.addBloon(.{ .id = 2, .path = 0, .layer = 1, .hp = 1, .pos = .{ .x = 10 }, .distance = 5, .wind_step = 1 });
    try w.collisions.beginFill(w.alloc, 1);
    w.collisions.add(1, w.bloons.items[1].pos, w.data.layers[1].radius);
    const brackets = [_]flight.Bracket{ .{ .path = 0, .distance = 40 }, .{ .path = 0, .distance = 5 } };
    var shot = mutation_shot;
    shot.motion.search_at = 0;
    flight.process(.{ .distance = 50 }, &w, &shot, &brackets);
    try std.testing.expectEqual(1, shot.target);
    shot.motion.search_at = 0;
    flight.process(.{ .distance = 20, .always = true }, &w, &shot, &brackets);
    try std.testing.expectEqual(2, shot.target);
}

test "knockback starts ten units past the first on-map segment centre" {
    const cache = track.Cache{ .points = undefined, .heights = null, .count = 0, .height_count = 0 };
    var path = track.Path{ .length = 40, .spawn = 10, .leak = 40, .segments = &.{.{ -160, 0, 1, 0, 40 }} };
    // The first two centres are at x = -156.5 and -149.5.
    try std.testing.expect(!pastEntrance(&path, cache, 20.49));
    try std.testing.expect(pastEntrance(&path, cache, 20.5));
    path.spawn = -1;
    try std.testing.expect(pastEntrance(&path, cache, 0));
}

test "lastAppliesFirst picks the last sorted timer by ID across different payloads" {
    var first = grow_block;
    first.kind = .SlowModel;
    first.name = "mark";
    first.speed = 0.75;
    var last = first;
    last.speed = 0.5;
    const specs = [_]Spec{ first, last };
    var timers = [_]Active{
        .{ .spec = 0, .weapon = 0, .start = 9, .expires = 20, .layers = 0, .due = null },
        .{ .spec = 1, .weapon = 1, .start = 0, .expires = 10, .layers = 0, .due = null },
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try mutationWorld(arena.allocator());
    w.data.effects = &specs;
    w.mutators.last_unique = &.{ true, true };
    const b = &w.bloons.items[0];
    b.effects = &timers;
    refresh(b, &w);
    try std.testing.expectEqual(@as(f32, 60), b.speed.?);
    try update(&w, 0, 10, .before_move);
    try std.testing.expectEqual(@as(f32, 90), b.speed.?);
}

test "mutator priority and unique slots survive a freeze cohort expiring" {
    var freeze = grow_block;
    freeze.kind = .FreezeModel;
    freeze.name = "Ice";
    freeze.moabs = true;
    freeze.speed = 0;
    var slow = grow_block;
    slow.kind = .SlowModel;
    slow.name = "Slow";
    slow.speed = 0.5;
    slow.unique = true;
    const specs = [_]Spec{ slow, freeze };
    var timers: [4]Active = undefined;
    for ([_]u32{ 0, 1, 1, 0 }, 0..) |id, i| {
        insertMutation(&specs, &timers, i, .{ .spec = id, .start = 0, .expires = if (id == 1) 10 else 20, .weapon = @intCast(i), .layers = 1, .due = null });
    }
    try std.testing.expectEqual(@as(u32, 1), timers[0].spec);
    try std.testing.expectEqual(@as(u32, 1), timers[1].spec);
    const layer = model.Layer{ .kind = .Bfb, .hp = 1, .step = 1, .speed = 48, .radius = 1, .danger = 1, .cash = 1, .leak = 1, .properties = 0, .camo = false, .moab = true, .distribute = true, .grow_frames = 180 };
    var b = Bloon{ .id = 1, .path = 0, .layer = 0, .hp = 1, .pos = .{}, .distance = 0, .effects = &timers };
    applyMutations(&b, layer, &specs, &.{});
    try std.testing.expectEqual(@as(f32, 2.5), b.speed.?);
    b.effects = timers[2..];
    applyMutations(&b, layer, &specs, &.{});
    try std.testing.expect(!b.frozen);
    try std.testing.expectEqual(@as(f32, 24), b.speed.?);
    b.effects = timers[3..];
    applyMutations(&b, layer, &specs, &.{});
    try std.testing.expectEqual(@as(f32, 24), b.speed.?);
}
