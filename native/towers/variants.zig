//! Keep the catalog immutable. A match interns only the attacks actually
//! changed by support, upgrades and temporary effects. Projectiles keep the
//! original index when a source is sold, moved, buffed or transformed.
const std = @import("std");
const model = @import("../catalog/model.zig");
const Attack = model.Attack;
const Behavior = model.AttackBehavior;
const Spec = @import("../bloons/status.zig").Spec;
const Allocator = std.mem.Allocator;
const none = model.none;
pub const Kind = @import("../catalog/types/variants.zig").Kind;

pub const Effect = struct {
    kind: Kind,
    value: f32,
    degrees: ?*const @import("paragon.zig").Rules = null,
    obyn: ?*const @import("support.zig").Obyn = null,
    additive: f32 = 0,
    bounce: ?*const @import("../combat/flight.zig").Bounce = null,
    modifier: ?*const model.Modifier = null,
    light: ?*const @import("heroes/adora.zig").Light = null,
    shells: ?*const @import("abilities/barrage.zig").Shells = null,
    club: ?*const @import("../powers/powers.zig").Club = null,
    handler: ?*const @import("handler.zig").Config = null,
    ammo: ?*const @import("../economy/resupply.zig").Ammo = null,
    shinobi: []const @import("../catalog/catalog.zig").Weapon = &.{},
};

pub const Effects = struct {
    count: usize = 0,
    items: [160]Effect = undefined,

    pub fn append(e: *Effects, v: Effect) !void {
        if (e.count == e.items.len) return error.TooManyMutators;
        e.items[e.count] = v;
        e.count += 1;
    }
    pub fn add(e: *Effects, kind: Kind, value: f32) !void {
        try e.append(.{ .kind = kind, .value = value });
    }
    pub fn slice(e: *const Effects) []const Effect {
        return e.items[0..e.count];
    }
};

pub const Change = struct {
    spectre: bool = false,
    secondary_travel: bool = false,
    avatar: ?u32 = null,
    scrap: ?f32 = null,
    grave: u32 = 0,
    local: ?f32 = null,
    inherit: ?[3]f32 = null,
    weapon: bool = true,
    payload_range: bool = false,
    critical: bool = false,
    reach: ?f32 = null,
    radius: ?f32 = null,
    paired_radius: ?f32 = null,
    explosion: bool = false,
    bonus: u32 = 0,
    shark_scale: f32 = 1,
};

const Entry = struct {
    base: u32,
    change: Change,
    effects: []const Effect,

    fn matches(entry: Entry, base: u32, change: Change, effects: []const Effect) bool {
        if (entry.base != base or entry.effects.len != effects.len or !std.meta.eql(change, entry.change)) return false;
        for (entry.effects, effects) |a, b| if (!std.meta.eql(a, b)) return false;
        return true;
    }
};

pub const Bank = struct {
    keys: std.ArrayList(Entry) = .empty,
    values: std.ArrayList(Attack) = .empty,
    base_specs: []const Spec = &.{},
    specs: std.ArrayList(Spec) = .empty,
    elite_layers: []const u32 = &.{},

    pub fn bindElite(bank: *Bank, alloc: Allocator, input: *const model.Inputs) !void {
        if (input.encounters.len == 0) return;
        var layers: std.ArrayList(u32) = .empty;
        for (input.layers, 0..) |layer, i| {
            if (layer.encounter == none) continue;
            const q = input.encounters[layer.encounter];
            if (q.elite and (q.family().main() or q.family().segment() or q.behavior == .Tombstone)) try layers.append(alloc, @intCast(i));
        }
        bank.elite_layers = layers.items;
    }

    pub fn statuses(bank: *const Bank) []const Spec {
        return if (bank.specs.items.len == 0) bank.base_specs else bank.specs.items;
    }

    pub fn clone(bank: *const Bank, alloc: Allocator) !Bank {
        const copy = Bank{ .elite_layers = try alloc.dupe(u32, bank.elite_layers), .keys = try bank.keys.clone(alloc), .values = try bank.values.clone(alloc), .base_specs = bank.base_specs, .specs = try bank.specs.clone(alloc) };
        for (copy.keys.items, copy.values.items) |*entry, *v| {
            entry.effects = try alloc.dupe(Effect, entry.effects);
            v.triggers = try alloc.dupe(model.Trigger, v.triggers);
            v.effects = try alloc.dupe(u32, v.effects);
            const modifiers = try alloc.dupe(model.Modifier, v.modifiers);
            for (modifiers) |*mod| {
                if (bank.elite_layers.len != 0 and mod.by_id.ptr == bank.elite_layers.ptr) mod.by_id = copy.elite_layers;
            }
            v.modifiers = modifiers;
            var slots = Behavior.edit(v.behaviors);
            slots.levels = try alloc.dupe(u32, slots.levels);
            slots.winds = try alloc.dupe(@import("../combat/impact.zig").Wind, slots.winds);
            if (slots.carrier) |*c| c.weapons = try alloc.dupe(@import("../catalog/catalog.zig").Weapon, c.weapons);
            slots.alternates = try alloc.dupe(@import("timing.zig").Alternate, slots.alternates);
            v.setBehaviors(try Behavior.build(&slots, alloc));
        }
        return copy;
    }

    pub fn get(bank: *const Bank, base: []const Attack, id: u32) *const Attack {
        return if (id < base.len) &base[id] else &bank.values.items[id - base.len];
    }

    pub fn derive(bank: *Bank, alloc: Allocator, base: []const Attack, id: u32, change: Change, effects: []const Effect) anyerror!u32 {
        if (id == none or (effects.len == 0 and std.meta.eql(change, Change{}))) return id;
        for (bank.keys.items, 0..) |entry, i| {
            if (entry.matches(id, change, effects)) return @intCast(base.len + i);
        }
        // Copy before recursing. Child variants can reallocate the bank.
        const original = bank.get(base, id).*;
        var v = original;
        var slots = Behavior.edit(original.behaviors);
        if (change.avatar) |id_child| {
            const children = try alloc.dupe(@import("../catalog/types/deployments.zig").Sentry.Design, slots.sentries);
            children[0].attack = id_child;
            slots.sentries = children;
        }
        if (change.local) |reach| v.reach = reach;
        if (change.inherit) |eject| v.eject = eject;
        // ScrapProjectile.OnEmit (10014e0) snapshots storage. The mutator
        // forwards this same amount to the projectile's descendants.
        var stored: ?f32 = null;
        if (change.scrap) |quantity| if (slots.scrap) |q| {
            if (q.threshold <= 0) return error.InvalidScrap;
            const amount = if (q.preload >= 0) q.preload else quantity;
            stored = amount;
            const factor = amount / q.threshold;
            v.radius += factor * q.radius;
            if (v.damage > 0) v.damage = @intFromFloat(@max(0, model.roundEven(@as(f32, @floatFromInt(v.damage)) + factor * q.damage)));
        };
        var boost: u32 = 0;
        var extra: std.ArrayList(model.Modifier) = .empty;
        if (change.weapon) applyWeapon(&v, &slots, effects, !change.secondary_travel);
        // RangeMutator.ApplyToChildProjectiles (1152e20) walks the
        // TravelStrait descendants, including EmitOnPop's projectile.
        if (change.payload_range and v.lifespan > 0) {
            var duration = v.lifespan;
            for (effects) |effect| if (effect.kind == .range) {
                duration += extraLifespan(v, effect);
            };
            if (duration != v.lifespan) v.lifetime = frames(duration * 60 + 0.5);
        }
        if (change.reach) |reach| v.reach = reach;
        if (change.radius) |r| v.radius = r;
        v.damage +|= change.bonus;
        for (effects) |effect| {
            const n = effect.value;
            switch (effect.kind) {
                .paragon => {
                    try effect.degrees.?.bonus(@intFromFloat(n)).apply(alloc, &v);
                    // PowerDegreeMutator.MutateTower (157f700) always adds
                    // FinalEliteBossDamageBonus, including at degree one.
                    if (v.damage != 0 and bank.elite_layers.len != 0) {
                        if (extra.items.len == 0) try extra.appendSlice(alloc, v.modifiers);
                        try extra.append(alloc, .{ .by_id = bank.elite_layers, .exact = true, .tags = 0, .every = false, .invert = false, .multiplier = 2, .uncapped = false, .add = 0 });
                    }
                },
                .primordial => if (slots.primordial != null) {
                    slots.primordial_active = true;
                    v.reach *= n;
                    if (slots.spread) |*s| if (s.jitter) |*radius| {
                        radius.* *= effect.additive;
                    };
                },
                .eruption => if (v.step > 0 and v.lifetime > 1) {
                    v.lifetime = frames(@as(f32, @floatFromInt(v.lifetime)) * n + 0.5);
                },
                .freezeScale => slots.freeze_scale *= n,
                .detonate => if (slots.rime != null) {
                    slots.detonate = n;
                },
                .petSpeed => if (slots.falcon) |*bird| {
                    bird.speed += n;
                },
                .petKnockback => slots.knockback_bonus = @intFromFloat(@max(n * 60, 0)),
                .petPromote => {
                    if (slots.shark) |*shark| shark.layer = shark.promoted;
                    if (slots.falcon != null and effect.handler != null) {
                        const cfg = effect.handler.?;
                        if (n == 3) v.filter.exclude = cfg.large;
                        if (n == 4) v.filter.exclude_layers = cfg.excluded;
                    }
                    if (effect.additive == 1 and n > 3 and v.damage > 0) v.override_distribution = true;
                },
                .coldChain => if (v.modifiers.len > 0 and effect.modifier != null) {
                    if (extra.items.len == 0) try extra.appendSlice(alloc, v.modifiers);
                    for (extra.items) |*modifier| {
                        if (modifier.states.len == 0 or !modifier.exact) continue;
                        modifier.by_id = effect.modifier.?.by_id;
                        modifier.tags = effect.modifier.?.tags;
                        modifier.no_tags = false;
                    }
                },
                .petStun => if (v.modifiers.len > 0) {
                    if (extra.items.len == 0) try extra.appendSlice(alloc, v.modifiers);
                    for (extra.items) |*modifier| for (modifier.states) |key| {
                        if (std.mem.eql(u8, key, "Stun")) modifier.add += n;
                    };
                },
                .ammo => {
                    const ammo = effect.ammo.?;
                    if (ammo.maim != none and effect.additive != 0 and change.weapon) {
                        const adjusted = try alloc.alloc(u32, v.effects.len + 1);
                        @memcpy(adjusted[0..v.effects.len], v.effects);
                        adjusted[v.effects.len] = ammo.maim;
                        v.effects = adjusted;
                    }
                    v.pierce += ammo.pierce;
                    v.immune &= ammo.immune;
                    v.damage = @intFromFloat(@min(2.0e9, @as(f32, @floatFromInt(v.damage)) * ammo.damage));
                    if (v.lifetime > 1) v.lifetime = frames(@as(f32, @floatFromInt(v.lifetime)) * ammo.life);
                },
                .pierce => v.pierce += n,
                .sharpeningStone => if (original.damage > 0 and @as(f32, @floatFromInt(original.immune)) == effect.additive) {
                    v.pierce += n;
                },
                .nautical => {
                    if (!slots.first_strike) v.damage = addDamage(v.damage, @as(f32, @floatFromInt(original.damage)) * n);
                    v.pierce += original.pierce * effect.additive;
                },
                .obyn => {
                    const q = effect.obyn.?;
                    if (slots.ward) |*ward| {
                        ward.radius *= q.radius;
                    } else if (slots.trap) |*trap| {
                        trap.capacity *= q.trees;
                    } else if (v.damage > 0) {
                        v.damage = @intFromFloat(@min(2e9, @as(f32, @floatFromInt(v.damage)) * n));
                    }
                },
                .pierceScale => v.pierce *= n,
                // NecromancerPierceMutator.Mutate (157a270) leaves
                // ordinary bolts and flame attacks untouched.
                .necroPierce => if (slots.rail_bound) {
                    v.pierce += original.pierce * (n - 1);
                },
                .pierceFromBase => {
                    // SupportShinobiTactics.Mutate (10bad90) stops on the
                    // first base projectile with the same name. Caltrops
                    // and shuriken share a name but have different pierce.
                    const pierce = for (effect.shinobi) |weapon| {
                        const p = &base[weapon.attack];
                        if (std.mem.eql(u8, original.projectile_name, p.projectile_name)) break p.pierce;
                    } else original.pierce;
                    v.pierce += pierce * n;
                },
                .damage => if (v.damage != 0) {
                    v.damage = addDamage(v.damage, n);
                },
                .bombDamage => if (slots.fall != null) {
                    boost = addDamage(boost, n);
                },
                .radius => v.radius *= 1 + n,
                .size => v.radius += v.radius * n,
                .splash => {
                    const count: usize = @intFromFloat(effect.additive);
                    for (0..count) |_| v.radius += original.radius * n;
                },
                .wind => if (slots.winds.len > 0) {
                    const winds = try alloc.dupe(@import("../combat/impact.zig").Wind, slots.winds);
                    for (winds) |*wind| wind.chance += n;
                    slots.winds = winds;
                },
                .zombies => if (slots.rail_bound) {
                    v.damage = addDamage(v.damage, n);
                    v.lifetime = frames(@as(f32, @floatFromInt(v.lifetime)) * effect.additive);
                },
                // SubCommanderSupport.Mutate (10b9a60) scales direct and
                // conditional bonuses. The separate First Strike attack is exempt.
                .commander => {
                    v.damage = @intFromFloat(std.math.clamp(@as(f64, @floatFromInt(v.damage)) * n, 0, 4294967295));
                    if (extra.items.len == 0) try extra.appendSlice(alloc, v.modifiers);
                    for (extra.items) |*mod| if (mod.states.len == 0) {
                        mod.add *= n;
                    };
                },
                .light => if (slots.seek) |*seek| {
                    // LongArmOfLightMutator (15e17d0) affects the main
                    // bolts, with speed and lifetime expressed per frame.
                    if (seek.pursuit) |*p| {
                        const light = effect.light.?;
                        v.reach *= n;
                        v.radius *= light.radius;
                        v.pierce *= n;
                        v.immune &= light.immune;
                        v.damage +|= light.damage;
                        seek.turn *= n;
                        p.minimum *= n;
                        p.maximum *= n;
                        p.acceleration *= n;
                        p.duration = frames(@as(f32, @floatFromInt(p.duration)) * n);
                        v.lifetime = p.duration;
                    }
                },
                .explosion => if (change.explosion) {
                    v.damage = addDamage(v.damage, n);
                },
                .shells => if (change.explosion) {
                    const shells = effect.shells.?;
                    v.damage +|= shells.damage;
                    if (extra.items.len == 0) try extra.appendSlice(alloc, v.modifiers);
                    try extra.appendSlice(alloc, shells.modifiers);
                },
                .heat => v.immune &= ~@as(u32, 17),
                .cursorAccuracy => if (slots.dispersion) |*d| {
                    d.* *= 1 - n;
                },
                .hitBlack => {
                    v.filter.exclude &= ~v.filter.hit_black;
                    v.collision.exclude &= ~v.collision.hit_black;
                },
                .mib, .takeAim => {
                    // SupportRemoveFilterOutTag.Mutate (10bad70).
                    v.filter.exclude &= ~(if (effect.kind == .mib) v.filter.mib else v.filter.take_aim);
                    v.collision.exclude &= ~(if (effect.kind == .mib) v.collision.mib else v.collision.take_aim);
                },
                .damageMultiplier => if (v.damage > 0) {
                    if (extra.items.len == 0) try extra.appendSlice(alloc, v.modifiers);
                    try extra.append(alloc, .{ .tags = 0, .every = true, .invert = false, .multiplier = n, .uncapped = false, .add = 0 });
                },
                .damageModifier, .acidicMixture => if (v.damage > 0) {
                    if (extra.items.len == 0) try extra.appendSlice(alloc, v.modifiers);
                    try extra.append(alloc, effect.modifier.?.*);
                },
                .velocity => if (v.step > 0) {
                    v.step += n * (1.0 / 60.0);
                },
                .ricochet => if (slots.bounce == null and (v.step > 0 or v.instant)) {
                    slots.bounce = effect.bounce.?.*;
                },
                // ProjectileSpeedSupport.Mutate (10ad450) skips
                // RandomRangeTravelStrait's separate speedFrames (ffa610).
                .speed => if (slots.random_range == null) {
                    // TravelStraitModel.set_Speed (1550300) converts
                    // units per second to per-frame travel last.
                    const frame: f32 = 1.0 / 60.0;
                    const speed = v.step / frame;
                    const whole = @round(speed);
                    const base_speed = if (whole * frame == v.step) whole else speed;
                    v.step = (base_speed + base_speed * n) * frame;
                },
                .attackCollision => {
                    // AttackCollisionMutator.Mutate (1149b10).
                    v.through = true;
                    v.ignore_blockers = true;
                    v.collision_sight = false;
                },
                .visibility => {
                    v.camo = true;
                    v.sees_camo = true;
                },
                .spread => {
                    if (v.angle != 0 and v.angle < 359.99) {
                        v.angle *= n;
                        v.offset *= n;
                        v.arc_step *= n;
                    }
                    slots.rotation_cone *= n;
                    if (slots.dispersion) |*d| d.* *= n;
                    if (slots.spread) |*s| {
                        s.angle *= n;
                        if (s.jitter) |*j| j.* *= n;
                    }
                },
                .removeImmune, .damageType => {
                    const bits: u32 = @intFromFloat(std.math.clamp(n, 0, 2147483520));
                    const mask = if (effect.kind == .removeImmune) ~bits else bits;
                    v.immune = if (effect.kind == .removeImmune) v.immune & mask else mask;
                    v.filter.properties &= mask;
                    v.collision.properties &= mask;
                },
                else => {},
            }
        }
        // Projectile.Initialise (fb2a40) and UpdatedModel (fb44d0) read
        // CappedPierce after support mutators have modified the model.
        if (v.max_pierce > 0) v.pierce = @min(v.pierce, v.max_pierce);
        if (extra.items.len > 0) v.modifiers = extra.items;
        const child = Change{ .weapon = false };
        // AddAcidicMixtureToProjectileMutator.Mutate (1504640) walks
        // descendant DamageOverTimeModels. The tick retains the emitted
        // projectile's modifiers even after the tower spends its charges.
        if (v.effects.len != 0 and effects.len != 0) {
            var periodic = Effects{};
            for (effects) |e| if (e.kind == .acidicMixture) {
                if (periodic.count == 0) try periodic.add(.removeImmune, 1);
                try periodic.append(e);
            } else if (e.kind == .paragon) {
                try periodic.append(e);
            };
            var ids: ?[]u32 = null;
            for (v.effects, 0..) |spec_id, i| {
                var spec = bank.statuses()[spec_id];
                const tick = periodic.count != 0 and spec.dot != none and spec.hex == 0;
                // Slow.Collide (1004cf0) obtains the projectile model's
                // mutator. RemoveMutator (1277250) compares by identity,
                // so an upgraded or buffed nail owns a separate pin.
                if (!tick and spec.payload == none and spec.kind != .SlowOnPopModel) continue;
                if (tick)
                    spec.dot = try bank.derive(alloc, base, spec.dot, child, periodic.slice());
                // EmitOnDestroy and other projectile-bearing behaviors
                // retain the projectile model from the original emission.
                if (spec.payload != none)
                    spec.payload = try bank.derive(alloc, base, spec.payload, .{ .weapon = false, .payload_range = !v.fixed_range }, effects);
                if (ids == null) ids = try alloc.dupe(u32, v.effects);
                if (bank.specs.items.len == 0) try bank.specs.appendSlice(alloc, bank.base_specs);
                ids.?[i] = @intCast(bank.specs.items.len);
                try bank.specs.append(alloc, spec);
            }
            if (ids) |derived| v.effects = derived;
        }
        if (slots.carrier) |*carrier| {
            const parts = try alloc.dupe(@import("../catalog/catalog.zig").Weapon, carrier.weapons);
            for (parts) |*part| part.attack = try bank.derive(alloc, base, part.attack, .{}, effects);
            carrier.weapons = parts;
        }
        if (slots.zombie) |*zombie| zombie.shot = try bank.derive(alloc, base, zombie.shot, child, effects);
        if (v.triggers.len != 0) {
            const triggers = try alloc.dupe(model.Trigger, v.triggers);
            // Contributions change the base bite cooldown. Only support
            // applied after that change scales the thrash interval.
            var unbuffed = original.rate;
            if (change.weapon) for (effects) |e| {
                if (e.kind == .petRate) unbuffed -= e.value;
            };
            const factor = if (unbuffed > 0) v.rate / unbuffed else 1;
            for (triggers) |*trigger| {
                const explosion = trigger.kind == .exhaust_pierce and trigger.destroy;
                if (explosion) for (effects) |e| if (e.shells) |shells| {
                    trigger.count +|= shells.count;
                };
                // RangeReductionZone.RangeMutator (14e1290) takes the first
                // TravelStrait below the attack, including a hitscan's shrapnel.
                const payload_range = change.weapon and !v.fixed_range and v.lifespan == 0 and trigger == &triggers[0] and
                    for (effects) |e| {
                        if (e.kind == .range and e.value < 0) break true;
                    } else false;
                trigger.child = try bank.derive(alloc, base, trigger.child, .{ .weapon = false, .payload_range = payload_range, .explosion = explosion, .bonus = boost, .shark_scale = factor, .scrap = stored }, effects);
            }
            v.triggers = triggers;
        }
        if (slots.shark) |*shark| {
            shark.thrash = try bank.derive(alloc, base, shark.thrash, child, effects);
            shark.rate = frames(@as(f32, @floatFromInt(shark.rate)) * change.shark_scale);
            shark.interval = frames(@as(f32, @floatFromInt(shark.interval)) * change.shark_scale);
        }
        if (slots.line) |*line| {
            line.first = try bank.derive(alloc, base, line.first, child, effects);
            line.end = try bank.derive(alloc, base, line.end, child, effects);
        }
        if (slots.other != none)
            slots.other = try bank.derive(alloc, base, slots.other, .{ .weapon = false, .reach = v.reach }, effects);
        if (slots.paired != none)
            slots.paired = try bank.derive(alloc, base, slots.paired, .{ .weapon = false, .reach = v.reach, .radius = change.paired_radius }, effects);
        if (slots.bonus_projectile) |*q| q.attack = try bank.derive(alloc, base, q.attack, child, effects);
        // AlternateProjectile (f8e2f0) receives the range mutator
        // on the alternate bomb. The primary dart keeps its own age.
        if (change.spectre) v.lifetime = original.lifetime;
        if (slots.alternates.len > 0) {
            const options = try alloc.dupe(@import("timing.zig").Alternate, slots.alternates);
            for (options) |*q| q.attack = try bank.derive(alloc, base, q.attack, .{ .weapon = false, .reach = v.reach, .payload_range = change.spectre }, effects);
            slots.alternates = options;
        }
        if (slots.alternate != none)
            slots.alternate = try bank.derive(alloc, base, slots.alternate, .{ .weapon = false, .reach = v.reach, .payload_range = change.spectre }, effects);
        if (change.grave > 0) {
            var normal = change;
            normal.grave = 0;
            const levels = try alloc.alloc(u32, change.grave + 1);
            levels[0] = try bank.derive(alloc, base, id, normal, effects);
            for (levels[1..], 1..) |*level, amount| {
                const bonus = [_]Effect{.{ .kind = .damage, .value = @floatFromInt(amount) }};
                level.* = try bank.derive(alloc, base, levels[0], .{ .weapon = false }, &bonus);
            }
            slots.levels = levels;
        } else if (slots.levels.len != 0) {
            const levels = try alloc.dupe(u32, slots.levels);
            for (levels) |*level| level.* = try bank.derive(alloc, base, level.*, child, effects);
            slots.levels = levels;
        }
        // CritMultiplier.GetProjectile (f96120) clones the modified
        // projectile, then overwrites its damage with the critical value.
        if (change.critical) {
            v.damage = original.damage;
        } else if (slots.rules) |*rules| if (rules.critical) |*crit| {
            var critical = change;
            critical.critical = true;
            crit.payload = try bank.derive(alloc, base, crit.payload, critical, effects);
        };
        const key: Entry = .{ .base = id, .change = change, .effects = try alloc.dupe(Effect, effects) };
        const index: u32 = @intCast(base.len + bank.values.items.len);
        try bank.keys.ensureUnusedCapacity(alloc, 1);
        v.setBehaviors(try Behavior.build(&slots, alloc));
        try bank.values.append(alloc, v);
        bank.keys.appendAssumeCapacity(key);
        return index;
    }
};

test "Primary Training scales straight speed before frame conversion and skips cluster travel" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var bank = Bank{};
    const straight = Attack{ .step = 4, .lifetime = 30, .damage = 1, .pierce = 1, .radius = 1, .period = 30, .reach = 10, .camo = false, .sees_camo = false };
    var cluster = straight;
    cluster.behaviors = &.{.{ .random_range = .{ 22, 40, 240 } }};
    const base = [_]Attack{ straight, cluster };
    const buff = [_]Effect{.{ .kind = .speed, .value = 0.25 }};
    const tack = try bank.derive(arena.allocator(), &base, 0, .{}, &buff);
    const bomb = try bank.derive(arena.allocator(), &base, 1, .{}, &buff);
    try std.testing.expectEqual(@as(f32, 5.0000005), bank.get(&base, tack).step);
    try std.testing.expectEqual(cluster.step, bank.get(&base, bomb).step);
}

test "Shinobi stacks use the first same-name projectile for base pierce" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var bank = Bank{};
    const main = Attack{ .projectile_name = "Projectile", .step = 1, .lifetime = 30, .damage = 1, .pierce = 4, .radius = 1, .period = 30, .reach = 10, .camo = false, .sees_camo = false };
    var secondary = main;
    secondary.pierce = 6;
    const base = [_]Attack{ main, secondary };
    const stack = Effect{ .kind = .pierceFromBase, .value = 1 - 0.92, .shinobi = &.{ .{ .attack = 0 }, .{ .attack = 1 } } };
    const id = try bank.derive(arena.allocator(), &base, 1, .{}, &.{ stack, stack, stack });
    try std.testing.expectApproxEqAbs(@as(f32, 6.96), bank.get(&base, id).pierce, 0.00001);
    try std.testing.expectEqual(6, base[1].pierce);
}

test "range support extends an on-pop shard without changing its firing rate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var spec = @import("../bloons/status.zig").grow_block;
    spec.event = .EmitOnPopModel;
    spec.payload = 1;
    var bank = Bank{ .base_specs = &.{spec} };
    const shard = Attack{ .step = 250.0 / 60.0, .lifetime = 10, .lifespan = 0.162, .damage = 5, .pierce = 3, .radius = 2, .period = 60, .reach = 0, .camo = false, .sees_camo = false };
    var main = shard;
    main.effects = &.{0};
    const base = [_]Attack{ main, shard };
    const id = try bank.derive(arena.allocator(), &base, 0, .{}, &.{
        .{ .kind = .range, .value = 0, .additive = 5 },
        .{ .kind = .rate, .value = 0.5 },
    });
    const resolved = bank.statuses()[bank.get(&base, id).effects[0]];
    const child = bank.get(&base, resolved.payload);
    try std.testing.expectEqual(11, child.lifetime);
    try std.testing.expectEqual(shard.period, child.period);
    try std.testing.expectEqual(10, base[1].lifetime);
}

test "critical payload inherits range and pierce but replaces damage" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var bank = Bank{};
    var main = Attack{ .step = 1, .lifetime = 30, .lifespan = 0.5, .damage = 8, .pierce = 7, .radius = 1, .period = 16, .reach = 10, .camo = false, .sees_camo = false };
    var critical = main;
    critical.damage = 80;
    main.behaviors = &.{.{ .rules = &.{ .critical = .{ .lower = 5, .upper = 10, .payload = 1 } } }};
    const base = [_]Attack{ main, critical };
    const id = try bank.derive(arena.allocator(), &base, 0, .{}, &.{
        .{ .kind = .range, .value = 0.1 },
        .{ .kind = .pierce, .value = 2 },
        .{ .kind = .damage, .value = 1 },
    });
    const normal = bank.get(&base, id);
    const crit = bank.get(&base, normal.get(.rules).?.critical.?.payload);
    try std.testing.expectEqual(33, crit.lifetime);
    try std.testing.expectEqual(9, crit.pierce);
    try std.testing.expectEqual(80, crit.damage);
    try std.testing.expectEqual(9, normal.damage);
    try std.testing.expectEqual(30, base[1].lifetime);
}

test "each derived projectile keeps its own pierce limit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var bank = Bank{};
    const limited = Attack{ .step = 1, .lifetime = 30, .damage = 1, .pierce = 1, .max_pierce = 2, .radius = 1, .period = 30, .reach = 10, .camo = false, .sees_camo = false };
    var unlimited = limited;
    unlimited.max_pierce = 0;
    const base = [_]Attack{ limited, unlimited };
    const buff = [_]Effect{.{ .kind = .pierce, .value = 3 }};
    const first = try bank.derive(arena.allocator(), &base, 0, .{}, &buff);
    const second = try bank.derive(arena.allocator(), &base, 1, .{}, &buff);
    try std.testing.expectEqual(@as(f32, 2), bank.get(&base, first).pierce);
    try std.testing.expectEqual(@as(f32, 4), bank.get(&base, second).pierce);
}

fn addDamage(damage: u32, amount: f32) u32 {
    return @intFromFloat(std.math.clamp(@as(f64, @floatFromInt(damage)) + @trunc(amount), 0, 4294967295));
}
fn frames(x: f32) u32 {
    return @intFromFloat(std.math.clamp(x, 1, 2147483520));
}
fn extraLifespan(v: Attack, effect: Effect) f32 {
    if (effect.value != 0) return v.lifespan * effect.value;
    return if (v.step != 0) effect.additive / (60 * v.step) else 0;
}

fn applyWeapon(v: *Attack, slots: *Behavior.Builder, effects: []const Effect, first_travel: bool) void {
    const original = v.*;
    var duration = v.lifespan;
    for (effects) |effect| {
        const n = effect.value;
        switch (effect.kind) {
            .club => {
                const q = effect.club.?;
                v.reach = @max(v.reach, q.reach);
                v.rate *= q.rate;
                v.count = 1;
                v.offset = 0;
                v.angle = 0;
                v.arc_step = 0;
                v.damage = addDamage(v.damage, q.damage);
                v.pierce += @trunc(q.pierce);
                v.radius = q.radius;
                if (v.immune != 0 and q.immune != 0) v.immune = q.immune;
                v.eject = q.eject;
            },
            .lifetime => duration *= n,
            .paragon => v.rate *= effect.degrees.?.bonus(@intFromFloat(n)).interval,
            .rate => v.rate *= n,
            .tornadoRate => if (slots.tornado) {
                v.rate *= n;
            },
            .obyn => if (slots.ward != null) {
                v.rate *= effect.obyn.?.rate;
            },
            .roundRate => v.rate = @max(effect.additive, v.rate / n),
            .rateDivisor => v.rate /= n,
            .swivel => slots.turn *= n,
            .arcCount => if (v.flags.arc_emission) {
                v.count += @intFromFloat(n);
                const gaps = if (@abs(v.angle - 360) <= 0.01) v.count else v.count - 1;
                v.arc_step = v.angle / @as(f32, @floatFromInt(gaps));
                v.offset = v.angle * 0.5;
            },
            .brewRate => v.rate -= v.rate * n,
            .petRate => v.rate -= n,
            .elite => slots.elite = n,
            .water => if (!v.fixed_range) {
                v.reach *= n;
            },
            .stack => if (!v.fixed_range) {
                v.reach *= n;
                if (first_travel) duration *= n;
            },
            .range, .brewRange => if (!v.fixed_range) {
                v.reach += if (n == 0) effect.additive else original.reach * n;
                if (effect.kind == .range and duration > 0) {
                    duration += extraLifespan(original, effect);
                }
            },
            .rangeAdd => if (!v.fixed_range) {
                v.reach += n;
            },
            .rangeScale => if (!v.fixed_range) {
                v.reach *= n;
            },
            else => {},
        }
    }
    if (duration != original.lifespan and duration > 0) v.lifetime = frames(duration * 60 + 0.5);
    if (v.rate != original.rate) {
        // UpdatedModel (f43470) calls CalcRateFrames (f40010) during a
        // reload too. WeaponRateMin caps the clock, not the model's rate.
        const minimum = if (slots.rules) |rules| rules.minimum else 0;
        const timing = @import("timing.zig").Rate.fromSeconds(@max(v.rate, minimum));
        v.period = timing.period;
        v.missed_rate = timing.missed;
    }
}

test "derived behaviors are independent of the original and survive a bank clone" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const base = [_]Attack{.{
        .step = 1,
        .lifetime = 30,
        .damage = 1,
        .pierce = 1,
        .radius = 1,
        .period = 30,
        .reach = 10,
        .camo = false,
        .sees_camo = false,
        .behaviors = &.{.{ .dispersion = 8 }},
    }};
    var bank = Bank{};
    const id = try bank.derive(arena.allocator(), &base, 0, .{}, &.{
        .{ .kind = .spread, .value = 0.5 },
        .{ .kind = .freezeScale, .value = 2 },
    });
    const copy = try bank.clone(arena.allocator());
    const derived = copy.get(&base, id);
    try std.testing.expect(derived.behaviors.ptr != bank.get(&base, id).behaviors.ptr);
    try std.testing.expectEqual(4, derived.get(.dispersion).?);
    try std.testing.expectEqual(2, derived.value(.freeze_scale));
    try std.testing.expectEqual(8, base[0].get(.dispersion).?);
    try std.testing.expect(!base[0].has(.freeze_scale));
}

test "Temple support extends Spectre bombs but keeps the dart flight time" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var bank = Bank{};
    const dart = Attack{ .step = 1, .lifetime = 53, .lifespan = 0.875, .damage = 1, .pierce = 1, .radius = 1, .period = 9, .reach = 10, .camo = false, .sees_camo = false, .behaviors = &.{.{ .alternate = 1 }} };
    var bomb = dart;
    bomb.lifespan = 100.0 / 60.0;
    bomb.lifetime = 100;
    bomb.behaviors = &.{};
    const base = [_]Attack{ dart, bomb };
    const id = try bank.derive(arena.allocator(), &base, 0, .{ .spectre = true }, &.{.{ .kind = .range, .value = 0.2 }});
    const primary = bank.get(&base, id);
    try std.testing.expectEqual(53, primary.lifetime);
    try std.testing.expectEqual(120, bank.get(&base, primary.value(.alternate)).lifetime);
    try std.testing.expectEqual(100, base[1].lifetime);
}
