//! Active bloon mutations. Effect slices are immutable across a child split.
//! Clocks belong to the affected bloon, including its inherited layer history.
const std = @import("std");
const model = @import("../catalog/model.zig");
const Bloon = @import("bloon.zig").Bloon;
const World = @import("../sim/world.zig").World;
const Emission = @import("../combat/projectile.zig").Emission;
const damage = @import("../combat/damage.zig");

const Scale = struct { speed: f32, frames: u32 };
pub const Adjustment = struct {
    tags: u64,
    invert: bool,
    reset: bool,
    prevent: bool,
    speed: f32,
    duration: f32,
    override: u32,
};

pub const Maim = struct { tags: u64, duration: u32 };
pub const Match = struct { names: []const []const u8, present: bool };

pub const Spec = struct {
    kind: enum { SlowModel, SlowOnPopModel, SlowForBloonModel, SlowMinusAbilityDurationModel, FreezeModel, AddBehaviorToBloonModel, AddBehaviorToSingleBloonModel, KnockbackModel, BloonSlapModel, SlowMaimMoabModel, AddTagToBloonModel, AddBonusDamagePerHitToBloonModel, RemoveDamageTypeModifierModel, RemoveBloonTypeModifierModel, ChilledModel },
    no_refresh: bool = false,
    unique: bool = false,
    cascade: bool = false,
    name: []const u8,
    layers: u32,
    frames: u32,
    after: bool,
    glue: u32,
    speed: f32,
    moabs: bool,
    block_growth: bool,
    on_collision: u32 = 0,
    leak_multiplier: f32 = 1,
    haunt: ?@import("../towers/heroes/corvus.zig").Haunt = null,
    hex: f32 = 0,
    adjustments: []const Adjustment,
    filter: model.Filter,
    on_damage: bool,
    dont_copy: bool,
    knockback: ?[3]f32,
    maim: []const Maim,
    bonus: u32,
    cold_bonus: u32 = 0,
    strip: u32,
    tag: u64,
    chance: f64,
    retain: bool,
    stun: bool,
    mark: f32,
    dot: u32 = model.none,
    interval: u32 = 0,
    delay: u32 = 0,
    immediate: bool = false,
    event: enum { none, EmitOnPopModel, EmitOnDestroyModel, CarryProjectileModel, ProjectileOverTimeModel, UnstableConcoctionSplashModel } = .none,
    payload: u32 = model.none,
    unstable: []const u32 = &.{},
    ignore_frame: bool = false,
    self_hit: bool = false,
    emit_on_destroy: bool = false,
    reward: ?[2]f32 = null,

    fn resolve(self: *const Spec, layer: model.Layer, duration: u32) ?Scale {
        // The maim table shares a catalog entry. The installed mutator
        // on a BAD is named MaimBad (154b390), not SlowMaimMoab.
        if (layer.bad and badRejects(if (self.maim.len != 0) "MaimBad" else self.name)) return null;
        if (self.kind == .SlowForBloonModel and layer.slow_immune) return null;
        if (self.kind == .FreezeModel and (layer.slow_immune or layer.moab and !self.moabs)) return null;
        var power = self.speed;
        var frames = duration;
        if (self.knockback) |k| {
            if (layer.slow_immune) return null;
            power = 1 - k[if (layer.moab) @as(usize, 2) else @intFromBool(layer.heavy)];
        }
        if (self.maim.len > 0) {
            frames = 0;
            for (self.maim) |m| {
                if (m.tags & layer.tags != 0) {
                    frames = m.duration;
                    break;
                }
            }
            if (frames == 0) return null;
            if (layer.bad and !self.moabs) power = 1;
        }
        for (self.adjustments) |adj| {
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
};

// BadImmunity.FilterMutation (131d2a0) reads the two string lists from
// BloonMutatorData in the build 27219645 game_data_assets_all bundle.
fn badRejects(id: []const u8) bool {
    if (std.mem.startsWith(u8, id, "Wind")) return true;
    const tags = [_][]const u8{
        "Slow",                         "Knockback",                "Stun",              "Ice:Regular",       "Ice:Super",               "AbsoluteZero:Regular",
        "Snowstorm:Regular",            "Permafrost",               "ArcticWind",        "PermaEliteFrost",   "Silas:Rime",              "Silas:Regular:Freeze",
        "FrozenCascade:Regular:Freeze", "ObynGreenfoot-Totem-Slow", "VineRuptureSlow",   "LotusTreeStun",     "Freeze:Popseidon:Normal", "IceParagon:MainFreeze",
        "IceParagon:Snowstorm",         "IceParagon:Arctic",        "IceParagon:Frozen", "Permafrost:Normal", "Glue",                    "GlueTrap",
        "leaping_smash_stun",
    };
    for (tags) |tag| if (std.mem.indexOf(u8, id, tag) != null) return true;
    return false;
}

fn scaled(frames: u32, factor: f32) u32 {
    return @intFromFloat(@min(2147483648, @as(f32, @floatFromInt(frames)) * factor));
}

pub const Active = struct {
    registration: Registration = .{},
    spec: u32,
    weapon: u32,
    expires: u32,
    layers: u32,
    due: ?u32,
    start: u32,
};

// AddBehaviorToBloonInZone.AddMutator (1007df0) installs an untimed
// priority-one mutator (153a540). Its position matters when copying even
// though it contributes no damage and has no firing weapon.
pub const grow_block = Spec{
    .kind = .AddBehaviorToBloonModel,
    .name = "GrowBlock",
    .layers = 0,
    .frames = model.none,
    .after = false,
    .glue = 0,
    .speed = 1,
    .moabs = false,
    .block_growth = true,
    .adjustments = &.{},
    .filter = .{},
    .on_damage = false,
    .dont_copy = false,
    .knockback = null,
    .maim = &.{},
    .bonus = 0,
    .strip = 0,
    .tag = 0,
    .chance = 0,
    .retain = false,
    .stun = false,
    .mark = 0,
};

pub fn growthZone(world: *World, b: *Bloon, inside: bool) !void {
    if (inside == b.zone_blocks_growth) return;
    if (inside) {
        // Zoned<Bloon>.BehaviorCreated adds its own timed slot even
        // when CopyMutatorsFrom already supplied the same mutator.
        const effects = try world.alloc.alloc(Active, b.effects.len + 1);
        @memcpy(effects[0..b.effects.len], b.effects);
        insertMutation(effects, b.effects.len, .{
            .spec = world.grow_block,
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
            if (e.weapon != model.none or e.spec != world.grow_block) continue;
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

// DamageOverTime.Process (1324450) is a separate delegate. A newly
// affected old bloon can run after a younger bloon's effect. Capture the
// boundaries of both creation streams when the delegate joins the list.
const Registration = struct {
    order: u64 = 0,
    bloon: u32 = 0,
    shot: u32 = 0,

    fn add(world: *World) Registration {
        world.effect_order += 1;
        return .{ .order = world.effect_order, .bloon = world.next_bloon, .shot = world.next_shot };
    }
};

const Pending = struct {
    index: usize,
    registration: Registration,

    fn compare(_: void, left: Pending, right: Pending) std.math.Order {
        return std.math.order(left.registration.order, right.registration.order);
    }
};

pub const Due = std.PriorityQueue(Pending, void, Pending.compare);

test "the older callback runs first even when its host moves last" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var queue: Due = .empty;
    try queue.push(arena.allocator(), .{ .index = 0, .registration = .{ .order = 3 } });
    try queue.push(arena.allocator(), .{ .index = 1, .registration = .{ .order = 1 } });
    try queue.push(arena.allocator(), .{ .index = 2, .registration = .{ .order = 2 } });
    for ([_]usize{ 1, 2, 0 }) |index| {
        try std.testing.expectEqual(index, queue.peek().?.index);
        _ = queue.pop();
    }
}

// Indices stay valid until the movement pass compacts the bloon list.
// An earlier callback can remove an effect or replace its host's layer.
pub fn runBefore(world: *World, comptime stream: enum { bloon, shot, end }, id: u32) !void {
    while (world.due_effects.peek()) |item| {
        if (stream != .end and @field(item.registration, @tagName(stream)) > id) break;
        _ = world.due_effects.pop();
        const b = &world.bloons.items[item.index];
        if (b.hp == 0) continue;
        for (b.effects, 0..) |effect, i| {
            if (effect.registration.order != item.registration.order) continue;
            const spec = world.data.effects[effect.spec];
            if (b.invulnerable and spec.event != .ProjectileOverTimeModel) break;
            // CheckTick (1323da0, 135db00) samples and advances only this
            // delegate. A preceding hit can have rewritten its clock.
            const due = effect.due orelse break;
            if (due > world.clock) break;
            const updated = try world.alloc.dupe(Active, b.effects);
            updated[i].due = world.clock +| spec.interval;
            b.effects = updated;
            if (spec.event == .ProjectileOverTimeModel) {
                try emitTimed(world, b, effect);
            } else try deal(world, item.index, effect);
            break;
        }
    }
}

fn matches(value: []const u8, key: []const u8) bool {
    return std.mem.startsWith(u8, value, key) and (value.len == key.len or value[key.len] == ':');
}

fn intrinsic(b: *const Bloon, world: *const World, name: []const u8) bool {
    if (b.sky.len != 0 and b.sky[0].has(world.clock, name)) return true;
    if (std.mem.eql(u8, name, "StripChildren")) return b.trojan > 0;
    if (std.mem.eql(u8, name, "Trance")) return b.trance != null;
    if (std.mem.eql(u8, name, "Wind")) return b.wind_step != 0;
    if (std.mem.eql(u8, name, "chipping_mutator")) return b.held_by != model.none;
    return false;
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
    for (b.effects) |e| if (std.mem.find(u8, world.data.effects[e.spec].name, key) != null) return true;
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

pub fn refresh(b: *Bloon, world: *const World) void {
    const layer = world.data.layers[b.layer];
    b.frozen = false;
    b.strip = 0;
    b.glue = 0;
    b.bonus = 0;
    b.cold_bonus = 0;
    b.tags = 0;
    b.growth_blocked = false;
    b.speed = null;
    for (b.effects) |e| {
        const spec = &world.data.effects[e.spec];
        const resolved = spec.resolve(layer, spec.frames) orelse continue;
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
    const spec = &world.data.effects[id];
    if (spec.kind == .FreezeModel and a.freeze_scale != 1) return attachFor(world, b, id, slot, scaled(spec.frames, a.freeze_scale));
    return attachWithBonus(world, b, id, slot, age, a.knockback_bonus);
}

pub fn attachWithBonus(world: *World, b: *Bloon, id: u32, slot: u32, age: u32, knockback: u32) !void {
    const spec = world.data.effects[id];
    const duration = if (spec.kind == .SlowMinusAbilityDurationModel) spec.frames -| age else if (spec.knockback != null) spec.frames +| knockback else spec.frames;
    try attachFor(world, b, id, slot, duration);
}

// Mutable.SortMutators (1277880) compares priority. SortedListLite
// inserts on the first equal midpoint, including during a copy. The
// Slow and AddBehaviorToBloon constructors both use priority one.
fn insertMutation(effects: []Active, len: usize, entry: Active) void {
    const middle = len / 2;
    std.mem.copyBackwards(Active, effects[middle + 1 .. len + 1], effects[middle..len]);
    effects[middle] = entry;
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

pub fn attachFor(world: *World, b: *Bloon, id: u32, slot: u32, duration: u32) !void {
    const spec = &world.data.effects[id];
    const layer = world.data.layers[b.layer];
    if (spec.knockback != null and !b.canPush(world, layer)) return;
    // BloonSlap.Collide (fae230) clears the ordinary stun before reversing motion.
    if (spec.kind == .BloonSlapModel) try clear(world, b, &.{"Stun:Normal"});
    if (spec.no_refresh and has(b, world, spec.name)) return;
    if (spec.glue != 0 and spec.glue < b.glue or !spec.filter.allows(layer, b, world)) return;
    if (duration == 0) return;
    const resolved = spec.resolve(layer, duration) orelse return;
    // Hex.Initialise (1352d90) timestamps against simulation time.
    const start = if (spec.hex > 0) world.clock else b.elapsed;
    // Mutable.AddMutator (1275420) resets the first matching timer to
    // its original length. A cascading hit does not replace the payload,
    // add a slot or restart the periodic damage clock.
    if (spec.cascade) {
        for (b.effects, 0..) |old, i| {
            if (!std.mem.eql(u8, world.data.effects[old.spec].name, spec.name)) continue;
            if (old.expires -| start < resolved.frames) {
                const updated = try world.alloc.dupe(Active, b.effects);
                updated[i].expires = start +| (old.expires -| old.start);
                updated[i].start = start;
                b.effects = updated;
            }
            return;
        }
    }
    // DamageOverTime and ProjectileOverTime (1324130, 135e330) use roundTime.
    // The attached delegate cannot run in its registration tick.
    const periodic = periodicDamage(spec.*);
    const scheduled = periodic or spec.event == .ProjectileOverTimeModel;
    var registration = Registration{};
    const base = if (scheduled) world.clock else start;
    var due: ?u32 = if (spec.interval == 0) null else if (spec.immediate) base +| @as(u32, @intFromBool(scheduled)) else base +| spec.delay +| spec.interval;
    const effects = try world.alloc.alloc(Active, b.effects.len + 1);
    var len: usize = 0;
    for (b.effects) |e| {
        const old = world.data.effects[e.spec];
        if (std.mem.eql(u8, old.name, spec.name)) {
            // Freeze.Collide forwards cascadeMutators to AddMutatorForNumLayers
            // (12ee900). Without cascading, Mutable.AddMutator (1275420)
            // inserts another timer. Retain its place relative to slows.
            if (spec.kind == .FreezeModel and old.kind == .FreezeModel) {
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
        if (old.glue > 0 and old.glue < spec.glue) continue;
        effects[len] = e;
        len += 1;
    }
    if (scheduled and registration.order == 0) registration = .add(world);
    insertMutation(effects, len, .{ .registration = registration, .spec = id, .weapon = slot, .expires = start +| resolved.frames, .layers = spec.layers, .due = due, .start = start });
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
    if (spec.event == .CarryProjectileModel) {
        const request = Emission{
            .attack = spec.payload,
            .weapon = slot,
            .pos = b.pos,
            .height = b.height(world),
            .previous = &.{b.id},
            .carrier = .{ .host = b.id, .spec = id, .start = b.elapsed },
        };
        try request.release(world);
    }
}

// ProjectileOverTime.Process (135e720) samples the host at callback time.
fn emitTimed(world: *World, b: *const Bloon, e: Active) !void {
    const spec = world.data.effects[e.spec];
    const request = Emission{ .attack = spec.payload, .weapon = e.weapon, .pos = b.pos, .height = b.height(world), .previous = if (spec.self_hit) &.{} else &.{b.id} };
    try request.release(world);
}

// OnDestroy (135e540) forces the deadline only when emitOnDestroy is set.
fn finishTimed(world: *World, b: *const Bloon, e: Active) !void {
    if (world.data.effects[e.spec].emit_on_destroy or (e.due != null and e.due.? <= world.clock))
        try emitTimed(world, b, e);
}

pub fn popped(world: *World, b: *const Bloon) !void {
    for (b.effects) |e| {
        const spec = &world.data.effects[e.spec];
        // EmitOnDestroy.Emit (132b180) and EmitOnPop.PreDegrade (132bef0)
        // read the full transform before the outgoing layer is replaced.
        var request = Emission{ .attack = spec.payload, .weapon = e.weapon, .pos = b.pos, .height = b.height(world) };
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
                if (spec.event == .EmitOnDestroyModel and world.data.layers[b.layer].children.len > 0 and e.layers > 1) continue;
            },
            else => continue,
        }
        try request.release(world);
    }
}

pub fn degrade(world: *World, b: *Bloon, moab: bool, sibling: bool) !void {
    if (b.effects.len == 0) return;
    const effects = try world.alloc.alloc(Active, b.effects.len);
    var len: usize = 0;
    for (b.effects) |e| {
        const spec = &world.data.effects[e.spec];
        if (e.layers == 1 or moab and !spec.retain or sibling and spec.dont_copy) continue;
        effects[len] = e;
        effects[len].layers -|= 1;
        len += 1;
    }
    b.effects = effects[0..len];
    refresh(b, world);
}

// A damage task can pass through several intermediate layers. Only the
// published survivors have entities on which to install new delegates.
pub fn publish(world: *World, b: *Bloon, sibling: bool) !void {
    if (sibling) b.zone_blocks_growth = false;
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
        for (b.effects, 0..) |e, i| insertMutation(effects, i, e);
    } else @memcpy(effects, b.effects);
    // Mutable.CopyMutatorsFrom (1275fb0) applies the new list once,
    // after all insertions. Existing delegates keep their process slots.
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
            e.registration = .add(world);
            e.due = if (spec.immediate) world.clock +| 1 else world.clock +| spec.delay +| spec.interval;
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

pub const Phase = enum { combat, before_move, after_move };

fn phaseOf(spec: Spec) Phase {
    // SlowMaimMoab.Collide (1004220) adds a timed mutator. ProcessMute
    // (1276ef0) consumes the current round tick before applying movement.
    // Slow.Collide (1004cf0) and Freeze.Collide (fe4020) both use
    // AddMutatorForNumLayers (12ee900) with the same round clock,
    // including the tick of application.
    if (spec.maim.len != 0 or spec.kind == .SlowModel or spec.kind == .FreezeModel or spec.kind == .ChilledModel or spec.knockback != null or
        spec.event == .CarryProjectileModel) return .before_move;
    // DamageOverTime.Process (1324450) checks the surviving layer.
    return if (periodicDamage(spec) or spec.event == .ProjectileOverTimeModel) .after_move else .combat;
}

pub fn update(world: *World, index: usize, elapsed: u32, comptime phase: Phase) !void {
    const after_move = phase == .after_move;
    const b = &world.bloons.items[index];
    if (b.hp == 0 or b.effects.len == 0) return;
    const previous = b.effects;
    for (previous) |e| {
        const spec = world.data.effects[e.spec];
        if (phaseOf(spec) != phase) continue;
        const now = if (spec.hex > 0) world.clock else elapsed;
        if (e.expires <= now or (e.due != null and e.due.? <= (if (after_move) world.clock else now))) break;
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
        if (spec.event == .ProjectileOverTimeModel and e.due != null and e.due.? <= world.clock)
            try world.due_effects.push(world.alloc, .{ .index = index, .registration = e.registration });
        next[count] = e;
        if (!after_move and e.due != null and e.due.? <= now) next[count].due = now +| spec.interval;
        count += 1;
    }
    b.effects = next[0..count];
    if (count != previous.len) refresh(b, world);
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
        if (after_move and expired) {
            const name = world.data.effects[e.spec].name;
            for (next[0..count]) |*other| {
                if (!std.mem.eql(u8, world.data.effects[other.spec].name, name)) continue;
                other.registration = e.registration;
                other.due = due;
                if (due <= world.clock) try world.due_effects.push(world.alloc, .{ .index = index, .registration = e.registration });
                continue :entries;
            }
        }
        if ((!after_move or expired) and due > (if (after_move) world.clock else now)) continue;
        const live = &world.bloons.items[index];
        if (live.hp == 0 or live.invulnerable) break;
        const spec = &world.data.effects[e.spec];
        if (spec.dot == model.none) continue;
        if (spec.hex > 0 and e.expires <= now) continue;
        if (after_move and !expired) {
            try world.due_effects.push(world.alloc, .{ .index = index, .registration = e.registration });
        } else try deal(world, index, e);
    };
}

// SpawnChildren (1362320) removes mutators before UpdateRootModel.
// OnDestroy (1324270) calls CheckTick on that outgoing model. The
// damage task itself runs after the current split has been published.
pub fn finishRemoved(world: *World, index: usize, outgoing: *const Bloon) anyerror!void {
    const survivors = world.bloons.items[index].effects;
    for (outgoing.effects) |e| {
        if (e.registration.order == 0) continue;
        for (survivors) |kept| {
            if (kept.registration.order == e.registration.order) break;
        } else {
            if (world.data.effects[e.spec].event == .ProjectileOverTimeModel) {
                try finishTimed(world, outgoing, e);
                continue;
            }
            if (e.due == null or e.due.? > world.clock) continue;
            if (world.bloons.items[index].hp == 0) return;
            const dot = world.data.effects[e.spec].dot;
            const points = world.attack(dot).damageAgainst(outgoing, world);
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
    const points = if (spec.hex > 0) @import("../towers/heroes/hex.zig").points(layer, spec.hex) else payload.damageAgainst(live, world);
    if (points > 0) try damage.degrade(world, null, index, spec.dot, e.weapon, points + live.bonus, &.{});
}

pub fn clear(world: *World, b: *Bloon, keys: []const []const u8) !void {
    if (keys.len == 0 or b.effects.len == 0) return;
    const kept = try world.alloc.alloc(Active, b.effects.len);
    var count: usize = 0;
    effects: for (b.effects) |e| {
        const spec = &world.data.effects[e.spec];
        for (keys) |name| if (matches(spec.name, name)) continue :effects;
        kept[count] = e;
        count += 1;
    }
    b.effects = kept[0..count];
    refresh(b, world);
}
