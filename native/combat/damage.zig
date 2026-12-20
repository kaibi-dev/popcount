//! Damage and child emission are one transaction. A child can be seen by the
//! next shot in the same frame, but never by an earlier hit on its parent.
const std = @import("std");
const bloon = @import("../bloons/bloon.zig");
const eval = @import("eval.zig");
const status = @import("../bloons/status.zig");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const Shot = @import("projectile.zig").Shot;
const Bloon = bloon.Bloon;

// BloonPropertyHelper.DestroysProjectilesIfImmune (5165e0). The static
// dictionary maps Frigid to White | Purple. Only that mask adds White
// to the normal Lead | Purple | Frozen depletion flags.
fn depletes(properties: u32, immunity: u32) bool {
    const flags: u32 = if (immunity == 0x0c) 0x1d else 0x19;
    return properties & immunity & flags != 0;
}

test "immune contact and projectile destruction are independent" {
    try std.testing.expect(!depletes(2, 2));
    try std.testing.expect(!depletes(4, 4));
    try std.testing.expect(depletes(4, 12));
    try std.testing.expect(depletes(1, 1));
    try std.testing.expect(depletes(8, 8));
    try std.testing.expect(depletes(16, 16));
    try std.testing.expect(!depletes(3, 2));
}

fn sibling(world: *World, shot: ?*Shot, parent: Bloon, layer: u32) !usize {
    if (world.bloons.items.len >= model.max_entities) return error.TooManyBloons;
    var child = parent;
    child.id = world.next_bloon;
    world.next_bloon += 1;
    const lineage = try world.alloc.alloc(u32, parent.ancestors.len + 1);
    @memcpy(lineage[0..parent.ancestors.len], parent.ancestors);
    lineage[parent.ancestors.len] = parent.id;
    child.ancestors = lineage;
    try inherit(world, parent.id, child.id);
    // CopyMutatorsFromBloon (12ef650) includes BuffBloonSpeed's boost.
    if (world.boss.wind.get(parent.id)) |owner| try world.boss.wind.put(world.alloc, child.id, owner);
    if (shot) |source| {
        if (!source.hasHit(child.id)) try source.remember(world.alloc, child.id);
    }
    try bloon.degrade(&child, world, layer, true);
    const index = world.bloons.items.len;
    try world.bloons.append(world.alloc, child);
    return index;
}

fn inherit(world: *World, parent: u32, id: u32) !void {
    for (world.shots.items) |*other| {
        if (other.hasHit(parent)) try other.remember(world.alloc, id);
    }
    for (world.created.items) |*other| {
        if (other.hasHit(parent)) try other.remember(world.alloc, id);
    }
}

pub fn strike(world: *World, shot: *Shot, target: usize) !void {
    return strikeAt(world, shot, target, false);
}

// MorphBloon.Collide credits non-regrown health before disabling child
// creation and updating the existing bloon. This is not a paid pop.
fn morph(world: *World, shot: *const Shot, b: *bloon.Bloon, to: u32) !void {
    const layer = world.data.layers[b.layer];
    if (!layer.morphable) return;
    // MorphBloon.Collide (ff4a00) calls Bloon.Damage before replacing
    // the model. UnstableConcoctionSplash.PreDegrade (13793d0) reads
    // the outgoing blimp's damage table and position.
    if (b.effects.len != 0) try status.popped(world, b, true);
    if (!b.unpaid and !world.data.weapons[shot.weapon].sold) {
        var original = layer;
        var remaining = b.restored;
        var health = b.health();
        while (remaining > 0 and original.children.len != 0) : (remaining -= 1) {
            original = world.data.layers[original.children[0]];
            health = original.hp;
        }
        world.cycles[shot.weapon].damage += (original.below + health) -| 1;
        // MorphBloon.Collide (ff4a00) follows the tracking credit with
        // Bloon.Damage for the full subtree except the surviving red.
        world.cycles[shot.weapon].pops += layer.total_layers -| 1;
    }
    b.restored = 0;
    b.orient(180);
    b.lost = &.{};
    b.regrow_in = 0;
    b.changeLayer(world.data.layers, to, false);
    b.hp = world.data.layers[to].hp;
    b.revived = false;
    try status.degrade(world, b, layer.moab, false);
}

pub fn strikeAt(world: *World, shot: *Shot, target: usize, spawning: bool) !void {
    const a = world.attack(shot.attack);
    const b = &world.bloons.items[target];
    if (a.behaviors.len == 0 and a.triggers.len == 0 and a.effects.len == 0 and
        b.effects.len == 0 and b.encounter == model.none and world.resistance == null and
        b.sky.len == 0 and world.rods.items.len == 0 and world.data.weapons[shot.weapon].sky == null)
    {
        if (shot.pierce < 1) return;
        try shot.remember(world.alloc, b.id);
        shot.motion.allow_first = false;
        const properties = b.properties(world.data.layers[b.layer]);
        if (properties & a.immune != 0) {
            if (!a.pass_immune and depletes(properties, a.immune)) shot.pierce = 0 else shot.consume(1);
            return;
        }
        shot.consume(1);
        if (a.contact_delay != 0) shot.motion.last_contact = world.tick;
        world.after.clearRetainingCapacity();
        const base = a.damage +| shot.motion.bonus_damage;
        if (base == 0 and a.modifiers.len == 0) return;
        var points = eval.damageAt(a, b, world, base, shot.elapsed + 1, shot.motion.damage_base, shot.motion.bounces > 0);
        if (points != 0) points = (points + b.bonus) +| shot.motion.winter_bonus;
        return degrade(world, shot, target, shot.attack, shot.weapon, points, &.{});
    }
    return strikeSpecial(world, shot, target, spawning);
}

noinline fn strikeSpecial(world: *World, shot: *Shot, target: usize, spawning: bool) !void {
    const a = world.attack(shot.attack);
    var b = &world.bloons.items[target];
    var layer = world.data.layers[b.layer];
    const age = shot.elapsed + 1;
    if (shot.pierce < a.cost(layer, true)) return;
    if (a.get(.trap)) |trap| if (!@import("../towers/trap.zig").allows(trap, shot, layer)) return;
    if (b.effects.len > 0) for (b.effects) |e| {
        b.removed |= world.data.effects[e.spec].on_collision;
    };
    if (world.resistance != null) try bloon.preCollision(b, world, shot.id);
    // ChilledModel.Mutate (151f4e0) skips the MOAB-class tags
    // (fc14d0). IncreasePierceConsumption.PreCollision (1353e30) applies the
    // chilled target's signed cost before CollideBloon (fb0f30).
    if (b.sky.len != 0 and b.sky[0].chill.until > world.clock and !layer.moab and !layer.is_boss and (a.damage != 0 or std.mem.eql(u8, a.projectile_name, "ProjectileModel_WindVacuum"))) {
        if (world.process_list.chill_costs.get(b.id)) |cost| shot.pierce = @max(1, shot.pierce - cost.cost);
    }
    try shot.remember(world.alloc, b.id);
    shot.motion.allow_first = false;
    // DamageInRingRadius.Collide (fd7890) uses Vector3Boxed.Distance
    // (1286250), including elevation even for planar collisions.
    if (a.value(.inner_ring) > 0) {
        const dz = shot.height - @import("../bloons/geometry.zig").height(b, world);
        if (@sqrt(shot.pos.sub(b.pos).len2() + dz * dz) < shot.radius * a.value(.inner_ring)) {
            shot.consume(a.cost(layer, false));
            return;
        }
    }
    var base = if (layer.moab) a.get(.moab_damage) orelse a.damage else a.damage;
    const instant_scrap = if (a.get(.scrap)) |s| s.kill > 0 and @as(f32, @floatFromInt(b.hp)) <= s.kill and
        (s.exclude & layer.tags) == 0 else false;
    base +|= shot.motion.bonus_damage;
    if (shot.remains_damage) |value| base = value;
    const cold_bonus = if (a.value(.cold)) b.cold_bonus else 0;
    if (instant_scrap) base = 1_000_000_000;
    if (a.get(.health)) |health| {
        if ((spawning or !health.spawn_only) and (health.tags == 0 or layer.tags & health.tags != 0)) {
            const maximum: f32 = @floatFromInt(if (spawning) b.hp else layer.hp);
            base +|= @intFromFloat(model.roundEven(maximum * health.percent));
        }
    }
    if (a.get(.seek)) |seek| {
        if (b.id == shot.target) {
            shot.motion.search_at = 0;
            if (seek.expire) shot.pierce = 1;
        }
    }
    if (a.get(.refund)) |rule| {
        if (world.rng.single() >= rule.threshold) {
            for (rule.names) |key| {
                if (status.has(b, world, key)) {
                    shot.pierce += @floatFromInt(rule.amount);
                    break;
                }
            }
        }
    }
    // RemoveBloonModifiers.Collide (ffb6a0) can pop Lead before
    // Slow.Collide. AddMutator (12eec30) forwards to those children.
    const before_removal = world.bloons.items.len;
    for (a.value(.cleanses)) |cleanse| {
        if (try @import("impact.zig").apply(&cleanse, world, b, shot.weapon, base > 0 and b.properties(layer) & a.immune == 0)) {
            try degrade(world, shot, target, cleanse.pop, shot.weapon, b.hp, &.{});
            b = &world.bloons.items[target];
        }
        layer = world.data.layers[b.layer];
    }
    const properties = b.properties(layer);
    const boss_blocked = b.encounter != model.none and @import("../boss/runtime.zig").blocked(world, b, shot.weapon);
    if (properties & a.immune != 0 or boss_blocked) {
        // AddBehaviorToBloon.Collide (fa6400) tests WillDamageBloon
        // only for applyOnlyIfDamaged. A fire-immune Purple can carry
        // a pending burn into its susceptible children.
        if (!boss_blocked) for (a.effects) |id| {
            const spec = &world.data.effects[id];
            if (spec.kind != .AddBehaviorToBloonModel or spec.on_damage) continue;
            if (spec.chance > 0 and (!eval.allows(spec.filter, layer, b, world) or world.rng.double() > spec.chance)) continue;
            try status.attachFromShot(world, b, id, shot.weapon, shot.elapsed, a);
        };
        if (b.encounter != model.none and !b.invulnerable) @import("../boss/runtime.zig").rejected(world, b, shot.weapon);
        // Projectile.CollideBloon (fb0f30) spends pierce even when
        // Bloon.Damage (12ef7f0) rejects damage without depleting the shot.
        if (!a.pass_immune and (boss_blocked or depletes(properties, a.immune))) {
            shot.pierce = 0;
            if (a.value(.keep_empty)) shot.ttl = 0;
        } else shot.consume(a.cost(layer, false));
        return;
    }
    shot.consume(a.cost(layer, false));
    if (b.encounter != model.none) {
        const extra = world.boss.actor(b).spec(world).pierce;
        if (extra > 0) shot.consume(extra);
    }
    if (a.value(.mine_delay) != 0) @import("../towers/mines.zig").lock(world, shot.weapon, a.value(.mine_delay));
    if (a.value(.trojan) != 0) b.trojan = a.value(.trojan);
    // KnockBloonOutOfBounds.Collide (fec6e0) removes Trance and
    // snapshots the direction away from the emitting tower (12fc330).
    if (a.value(.knock_speed) > 0 and b.knock == null and !layer.unliftable and !layer.is_boss and (layer.tags & a.value(.knock_exclude)) == 0) {
        const delta = b.pos.sub(world.data.weapons[shot.weapon].pos);
        const length = @sqrt(delta.len2());
        b.trance = null;
        if (length > 0) b.knock = .{ .slot = shot.weapon, .attack = shot.attack, .step = delta.scaled(a.value(.knock_speed) / length) };
    }
    if (a.get(.trance)) |rule| return @import("../towers/heroes/trance.zig").collide(world, shot, target, rule);
    if (a.get(.shark)) |rules| {
        if (@import("../towers/shark.zig").collide(world, shot, target, rules)) {
            return degrade(world, shot, target, shot.attack, shot.weapon, 1_000_000_000, &.{});
        }
    }
    if (a.get(.trap)) |trap| {
        try @import("../towers/trap.zig").eat(trap, world, shot, target);
        return;
    }
    if (a.value(.morph) != model.none) return morph(world, shot, b, a.value(.morph));
    var points = eval.damageAt(a, b, world, base, age, shot.motion.damage_base, shot.motion.bounces > 0);
    // Both Wizard and Inferno Ring fireballs run Damage.Collide (fdca20) before
    // CreateProjectileOnContact (fc89d0) tests whether its victim survived.
    const after_damage = points != 0 and a.triggers.len != 0 and
        (a.has(.lightning) or std.mem.eql(u8, a.attack_name, "AttackModel_Attack Fireball_") or
            std.mem.eql(u8, a.projectile_name, "ProjectileModel_FireballProjectile"));
    const after_retarget = a.has(.bounce) and std.mem.eql(u8, a.projectile_name, "ProjectileModel_GrenadeProjectile");
    if (a.triggers.len > 0 and !after_damage and !after_retarget) try @import("projectile.zig").trigger(shot, world, .contact, b.*, points > 0);
    if (a.get(.psi)) |psi| return @import("../towers/heroes/psi.zig").apply(psi, world, shot, b);
    if (a.contact_delay != 0) shot.motion.last_contact = world.tick;
    if (a.get(.bounce)) |bounce| {
        if ((shot.pierce > 0 or after_retarget) and shot.motion.bounces < bounce.limit) {
            // RetargetOnContact.Collide (ffde40) turns an undelayed
            // projectile before travel, while targets are still unmoved.
            if (bounce.delay == 0 and !a.instant) {
                const found = @import("flight.zig").select(bounce, shot, world, false);
                if (after_retarget and bounce.expire and found == null) shot.ttl = 0;
            } else {
                const now = if (a.instant and a.at_target and bounce.delay != 0) world.tick else shot.elapsed;
                shot.motion.bounce_due = now +| bounce.delay;
            }
        }
    }
    if (after_retarget) try @import("projectile.zig").trigger(shot, world, .contact, b.*, points > 0);
    if (a.has(.push) and points == 0) @import("impact.zig").displace(world, b, a, false);
    // The Temple projectile registers its dormant Wind before Damage.
    // Wind.Collide (101ddd0) checks IsBloonValidForPushback (12f28a0)
    // and samples even a zero chance before a lethal hit removes the layer.
    const winds = a.value(.winds);
    const wind_first = base == 0 or (winds.len != 0 and (winds[0].chance == 0 or winds[0].high > 99999 and winds[0].low == 0));
    if (wind_first) for (winds) |wind| try @import("impact.zig").blow(world, b, wind);
    if (a.remove.len != 0 and b.effects.len != 0) {
        const outgoing = b.*;
        try status.clear(world, b, a.remove);
        if (outgoing.effects.len != b.effects.len) {
            try status.finishRemoved(world, target, &outgoing);
            b = &world.bloons.items[target];
            if (b.hp == 0) return;
            layer = world.data.layers[b.layer];
        }
    }
    const collector = world.data.weapons[shot.weapon].scrapper;
    if (a.get(.capture)) |c| {
        // AddToScrapper.Collide (fa9490) breaks Lead (14b9930)
        // through Bloon.Damage (12ef7f0) before the scrap payload.
        if (c.storage and collector != model.none and layer.lead) {
            try degrade(world, shot, target, shot.attack, shot.weapon, 1, &.{});
            @import("../towers/scrapper.zig").creditLead(world, collector, a, c.per_layer);
            b = &world.bloons.items[target];
            if (b.hp == 0) return;
            layer = world.data.layers[b.layer];
        }
        if (!c.storage and collector != model.none) try @import("../towers/scrapper.zig").attach(&world.scrappers[collector], world, collector, b);
    }
    world.after.clearRetainingCapacity();
    for (a.effects) |id| {
        const spec = &world.data.effects[id];
        if (b.shield_hits != 0 and (spec.on_damage or spec.kind == .SlowOnPopModel)) continue;
        if (spec.kind == .SlowOnPopModel and points < b.health()) continue;
        if (spec.on_damage and eval.damageAt(a, b, world, base, age, shot.motion.damage_base, shot.motion.bounces > 0) == 0) continue;
        if (spec.kind == .AddBehaviorToSingleBloonModel) {
            // AddBehaviorToSingleBloon.Collide (fa6fe0) clears the old
            // target by mutation id. Bounces cannot transfer this mark.
            if (shot.hits.items.len > 1 or shot.motion.bounces != 0) continue;
            const timer = &world.cycles[shot.weapon].timing;
            timer.focused = status.has(b, world, spec.name);
            if (timer.marked != b.id) {
                if (world.indexOf(timer.marked)) |old| try status.clear(world, &world.bloons.items[old], &.{spec.name});
                timer.marked = b.id;
            }
        }
        if (spec.chance > 0) {
            if (!eval.allows(spec.filter, layer, b, world) or world.rng.double() > spec.chance) continue;
        }
        if (spec.after and (base > 0 or points > 0)) {
            try world.after.append(world.alloc, id);
        } else {
            try status.attachFromShot(world, b, id, shot.weapon, shot.elapsed, a);
            // Bloon.AddMutator (12eec30) also visits the children created
            // by a cleanse or a final tick during RemoveMutatorsFromBloon.
            for (world.bloons.items[before_removal..]) |*child|
                try status.attachAfterShot(world, child, id, shot.weapon, shot.elapsed, a, true);
        }
    }
    if (b.properties(layer) & a.immune != 0) return;
    // Damage.Collide (fdca20) applies tag bonuses before the damage
    // cap. A zero-base missile can still damage its MOAB target.
    if (base == 0 and points == 0 and cold_bonus == 0 and !a.has(.rime)) return;
    if (a.get(.rules)) |rules| if (rules.crit_roll) |crit| {
        if (shot.motion.rolled == null) shot.motion.rolled = world.rng.double() <= shot.motion.crit_chance;
        if (shot.motion.rolled.?) {
            const initial: f32 = @floatFromInt(eval.damageAt(a, b, world, base, age, shot.motion.damage_base, shot.motion.bounces > 0));
            points = @intFromFloat(@max(0, model.roundEven(initial * crit[2] + crit[3])));
        }
    };
    if (b.effects.len > 0) {
        if (!(shot.motion.rolled orelse false)) points = eval.damageAt(a, b, world, base, age, shot.motion.damage_base, shot.motion.bounces > 0);
        if (world.data.weapons[shot.weapon].marks) {
            for (b.effects) |effect| {
                const multiplier = world.data.effects[effect.spec].mark;
                if (multiplier > 0) points = @intFromFloat(model.roundEven(@as(f32, @floatFromInt(points)) * multiplier));
            }
        }
    }
    // IncreaseDamageFromType.GetModifiedDamage (1353b10) runs on
    // the host after Damage.Collide (fdca20) caps projectile damage.
    points +|= cold_bonus;
    if (points != 0) {
        points += b.bonus;
        // Haunt.GetModifiedDamage (1351870) checks the current Purple
        // immunity bit after support and damage type changes.
        if (a.immune & 8 != 0) for (b.effects) |e| {
            if (world.data.effects[e.spec].haunt) |q| points +|= q.bonus;
        };
    }
    if (a.get(.zombie)) |z| if (b.shield_hits == 0 and points >= b.health()) {
        if (world.magus) |*m| if (m.owner == world.data.weapons[shot.weapon].owner and m.spend(z.cost)) {
            try @import("../towers/magus.zig").emit(world, shot.weapon, z.shot, b.path, b.distance, &.{});
        };
    };
    const before = world.cycles[shot.weapon].damage;
    const pops = world.cycles[shot.weapon].pops;
    const had_contact = shot.motion.sky_hit;
    var stun: ?*const @import("../towers/sky.zig").Rule = null;
    if (instant_scrap) points = base;
    if (points != 0) {
        if (shot.remains_damage == null and shot.motion.winter_bonus != 0) points +|= shot.motion.winter_bonus;
        const sky = @import("../towers/sky.zig");
        const wind = sky.windBurst(a);
        if (!wind and (b.sky.len != 0 or world.rods.items.len != 0)) try sky.discharge(world, shot, b, a.immune);
        if (a.value(.sky).len != 0) {
            const impact = try @import("../towers/sky.zig").strike(world, shot, b, a.value(.sky), points);
            points = impact.damage;
            stun = impact.stun;
            // Windlash.Collide (101e160) emits its fan and vacuum before
            // LightningRodManager.OnBloonDamaged (1061700) emits the bolt.
            if (wind) try sky.discharge(world, shot, b, a.immune);
        }
        if (world.data.weapons[shot.weapon].sky != null) @import("../towers/sky.zig").hit(world, shot.weapon, b, false);
    }
    const hit_id = b.id;
    const first_child = world.bloons.items.len;
    try degrade(world, shot, target, shot.attack, shot.weapon, points, world.after.items);
    // Galvanized.Collide (fe55d0) calls WillDamageBloon (12f66c0)
    // after Damage.Collide. A fully destroyed branch is ineligible,
    // even when the struck layer itself had several descendants.
    if (!had_contact and shot.motion.sky_hit and world.bloons.items[target].hp == 0) {
        for (a.value(.sky)) |rule| if (rule == .charge) {
            shot.motion.sky_hit = false;
        };
    }
    // DetonateEffect.Collide (fdec30) is a separate damage task.
    // A lethal first hit has already removed the freeze and its roll.
    if (a.value(.detonate) > 0) {
        const host = &world.bloons.items[target];
        if (host.hp != 0 and host.frozen) {
            const extra = try @import("../towers/frost.zig").detonate(world, host, a.value(.detonate));
            if (extra > 0) try degrade(world, shot, target, shot.attack, shot.weapon, extra, &.{});
        }
    }
    // SilasApplyRime.Collide (10020b0) runs on pass 1 after Damage
    // on pass 0. A lethal hit leaves no frozen host for the blast.
    if (a.get(.rime)) |rime| {
        var i = target;
        while (i < world.bloons.items.len) : (i = if (i == target) first_child else i + 1) {
            const survivor = &world.bloons.items[i];
            if (survivor.hp > 0 and survivor.properties(world.data.layers[survivor.layer]) & a.immune == 0)
                try @import("../towers/frost.zig").hit(rime, world, shot, survivor);
        }
    }
    // PushBack.Collide (ff9d30) follows Damage.Collide (fdca20).
    // CreatedChildren (1362320) spaces siblings before the survivor moves.
    if (a.has(.push) and points > 0 and world.bloons.items[target].hp > 0)
        @import("impact.zig").displace(world, &world.bloons.items[target], a, true);
    if (after_damage) try @import("projectile.zig").trigger(shot, world, .contact, world.bloons.items[target], points > 0);
    // Wind.Collide (101ddd0) checks the surviving layer. A lethal hit
    // fails IsBloonValidForPushback before consuming the chance roll.
    if (!wind_first and world.bloons.items[target].hp != 0) {
        for (winds) |wind| try @import("impact.zig").blowGroup(world, &world.bloons.items[target], world.bloons.items[first_child..], wind);
    }
    if (stun) |rule| {
        if (world.bloons.items[target].id == hit_id and world.bloons.items[target].hp != 0) {
            const first = world.bloons.items.len;
            const charge = world.bloons.items[target].sky[0].charge;
            try degrade(world, shot, target, shot.attack, shot.weapon, rule.charge.damage, &.{});
            try @import("../towers/sky.zig").applyStun(world, rule, target, first, charge, shot.attack);
        }
    }
    // CarryBloon.Collide (fbe820) deals extra damage to the first
    // tracked target for every subsequent matching collision.
    if (a.get(.carry)) |q| {
        if (shot.motion.carried == 0) {
            shot.motion.carried = hit_id;
        } else if (layer.tags & q.colliders != 0) {
            if (world.indexOf(shot.motion.carried)) |i| try degrade(world, shot, i, shot.attack, shot.weapon, q.damage, &.{});
        }
    }
    if (a.get(.capture)) |c| {
        if (c.storage and collector != model.none) {
            const cycle = &world.cycles[shot.weapon];
            const quantity = if (c.on_damage) cycle.damage - before else cycle.pops - pops;
            @import("../towers/scrapper.zig").collect(world, collector, a, &world.bloons.items[target], hit_id, c.per_layer, quantity);
        }
    }
}

pub fn degrade(world: *World, shot: ?*Shot, target: usize, payload: u32, slot: u32, amount: u32, after: []const u32) !void {
    const a = world.attack(payload);
    const initial = &world.bloons.items[target];
    if (initial.hp == 0) return;
    const source = &world.data.layers[initial.layer];
    if (initial.properties(source.*) & a.immune != 0) return;
    const weapon = &world.data.weapons[slot];
    // A hit that cannot branch needs neither a Bloon snapshot nor the
    // damage worklist. Exclude every owner with an independent credit sink.
    if (amount <= initial.hp and initial.encounter == model.none and initial.effects.len == 0 and
        initial.shield_hits == 0 and !initial.revived and initial.revive_as == model.none and
        initial.psi == null and after.len == 0 and world.corvus == null and
        (shot == null or shot.?.sentry == model.none) and weapon.momentum == model.none and
        !world.process_list.track_splits and (amount < initial.hp or
        (source.children.len <= 1 and !source.bad and initial.trojan == 0 and
            !weapon.marks and a.behaviors.len == 0 and world.aircraft.len == 0 and
            world.map_counters.len == 0 and world.data.graves.len == 0 and
            (shot == null or shot.?.motion.hook == null))))
    {
        const cycle = &world.cycles[slot];
        const repeated = initial.restored != 0;
        if (!repeated and !initial.unpaid) cycle.damage += amount;
        initial.hp -= amount;
        if (initial.hp != 0) return;
        if (world.holds != 0) world.check_psi = true;
        cycle.pops += 1;
        if (repeated) initial.restored -= 1;
        const cash: f32 = if (!repeated and !initial.unpaid and initial.wave != model.none) source.cash else 0;
        const multiplier = initial.payout;
        if (source.children.len != 0) {
            try bloon.degrade(initial, world, source.children[0], false);
            if (initial.hp != 0 and world.data.layers[initial.layer].circles.len != 0)
                world.collisionAxis(initial.layer).* = initial.axis;
        }
        const income = world.waveIncome(initial.wave) orelse weapon.income;
        return world.economy.creditPop(world, slot, false, model.none, cash * income * multiplier);
    }
    return degradeBranches(world, shot, target, payload, slot, amount, after);
}

noinline fn degradeBranches(world: *World, shot: ?*Shot, target: usize, payload: u32, slot: u32, amount: u32, after: []const u32) !void {
    const a = world.attack(payload);
    const initial = &world.bloons.items[target];
    const source_layer = initial.layer;
    const multiplier = initial.payout;
    // ExecuteDamageTask (12f1020) tests the incoming model once.
    // RecieveDamage (12f43d0) passes one distribution flag to the
    // stepper, which never rechecks immunity on intermediate children.
    const source = world.data.layers[source_layer];
    // Damage.Collide (fdca20) passes distributeToChildren separately
    // from the modified amount. PCAT 117 forces this flag on for zero
    // base damage, losing the MAD missile's non-distributing hit.
    const missile = a.damage == 0 and a.modifiers.len != 0 and a.triggers.len != 0 and a.triggers[0].kind == .exhaust_pierce;
    const distribute = !missile and a.distribute and (a.has(.trap) or a.has(.shark) or a.override_distribution or
        source.distribute or a.value(.force_carry) & source.tags != 0);
    const birth = initial.revive_as;
    // ExecuteDamageTask (12f1020) calls GetModifiedDamage, then Damage
    // even when the cap was zero. One charge per accepted damage task,
    // independent of the amount or the number of descendants.
    if (initial.shield_hits != 0 and amount != 0) {
        initial.shield_hits -= 1;
        for (after) |id| try status.attachFromShot(world, initial, id, slot, if (shot) |p| p.elapsed else 0, a);
        return;
    }
    const cycle = &world.cycles[slot];
    const first_child = world.bloons.items.len;
    // UpdateDamageResult (1308e40) uses the incoming lowest layer for
    // every branch of this hit. SpawnChildren (1362320) only suppresses
    // future rewards on extra survivors of a regrown split.
    const regrown_origin = initial.restored != 0;
    const outgoing = initial.*;
    const rewards = outgoing.effects;
    const hit_position = world.bloons.items[target].pos;
    const hit_height = if (world.corvus != null) @import("../bloons/geometry.zig").height(&world.bloons.items[target], world) else 0;
    const before = cycle.pops;
    const dealt = cycle.damage;
    // CreditPopsToParentTower.OnBloonDamaged (1044910) forwards
    // non-regrow damage only. OnDestroy (1044a40) clears the parent
    // binding, so lingering shots can still hit but cannot credit it.
    const sentry = if (shot) |s| s.sentry else model.none;
    const active_sentry = if (sentry != model.none) for (world.sentries.items, 0..) |unit, i| {
        if (unit.id == sentry) break i;
    } else null else null;
    defer if (active_sentry) |i| {
        const unit = &world.sentries.items[i];
        unit.damage += cycle.damage - dealt;
        // Bloon.Degrade (12f0160) also credits numOfDegrades to
        // the live tower's parent, independently of damage credit.
        unit.pops += cycle.pops - before;
    } else if (sentry != model.none) {
        cycle.damage = dealt;
        cycle.pops = before;
    };
    const spirit = if (world.corvus) |*c| c.slot == slot and @import("../towers/heroes/corvus.zig").childAttack(c, world, payload) else false;
    defer if (spirit) {
        cycle.companion.damage += cycle.damage - dealt;
        cycle.companion.pops += cycle.pops - before;
    };
    var used: u32 = 0;
    var paid: u32 = 0;
    const work = &world.branches;
    work.start(target, amount);
    var cash: f32 = 0;
    var additive: f32 = 0;
    while (true) {
        const task = work.take() orelse blk: {
            const branch = work.siblings.pop() orelse break;
            const index = try sibling(world, shot, branch.parent, branch.layer);
            break :blk @import("branches.zig").Hit{ .index = index, .damage = branch.damage };
        };
        // Save indices across append, never pointers into a growable list.
        const enemy = &world.bloons.items[task.index];
        const layer = world.data.layers[enemy.layer];
        const points = if (enemy.encounter != model.none)
            try @import("../boss/runtime.zig").damage(world, enemy, payload, slot, task.damage, shot != null)
        else
            task.damage;
        if (enemy.revived and points != 0) {
            enemy.hp = 0;
            enemy.revived = false;
        }
        const taken = @min(points, enemy.hp);
        if (task.index == target) used += taken;
        enemy.hp -= taken;
        // AddBossSkinMutator (131ce40) sets alwaysRecordsDamage on
        // the live model. Distributed child layers retain the zero
        // lowestLayerNumber (GetNonRegrowDamageForLayers, 1307bd0).
        if (enemy.restored == 0 and !enemy.unpaid and (enemy.wave != model.none or (task.index == target and enemy.layer == source_layer))) cycle.damage += taken;
        if (enemy.hp > 0) continue;
        if (enemy.encounter != model.none) @import("../boss/runtime.zig").killed(world, enemy);
        if (enemy.effects.len > 0) try status.popped(world, enemy, cycle.pops == before);
        if (world.holds != 0) world.check_psi = true;
        cycle.pops += 1;
        if (layer.bad and world.data.passives.len != 0) @import("../towers/abilities/ability.zig").bountyEvent(world, false);
        const repeated = enemy.restored > 0;
        if (repeated) {
            enemy.restored -= 1;
        } else if (!enemy.unpaid and enemy.wave != model.none) {
            // SpawnBloonsAction (1330ad0) gives boss emissions a zero
            // lowestLayerNumber. They count as pops without paying cash.
            cash += layer.cash;
            // DistributeCash.PostDegrade (1328e30) adds Trojan after the
            // round factor. StripChildren (154dc50) removes splits.
            if (enemy.trojan > 0) additive += enemy.trojan * @as(f32, @floatFromInt(layer.number));
            paid += 1;
        }
        if (enemy.effects.len != 0 and try @import("../towers/heroes/hex.zig").pop(world, enemy, layer)) {
            const children = layer.total_layers - 1;
            cycle.pops += children;
            if (!repeated and !enemy.unpaid) {
                paid += children;
                cash += layer.total_cash - layer.cash;
            }
            continue;
        }
        if (layer.children.len == 0 or enemy.trojan != 0) continue;
        const carry = if (distribute) points - taken else 0;
        const original = enemy.*;
        if (world.bloons.items.len + layer.children.len - 1 > model.max_entities) return error.TooManyBloons;
        // ConnectSteps (1306440) expands children in model order before
        // CreatedChildren (1362320) assigns offsets. Delay allocating later
        // siblings until the preceding branch has finished distributing.
        for (0..layer.children.len) |k| {
            const i = if (carry == 0) k else layer.children.len - 1 - k;
            const child_id = layer.children[i];
            if (i != 0 and original.lift != null and (!repeated or carry == 0)) {
                // UpdateDamageResult(blockSpawnChildren) strips extra states
                // while paying their total layer and health rewards.
                const extra = world.data.layers[child_id];
                cycle.pops += extra.total_layers;
                if (!repeated and !original.unpaid) {
                    cycle.damage += extra.hp + extra.below;
                    cash += extra.total_cash;
                    paid += extra.total_layers;
                }
                continue;
            }
            if (i != 0 and carry != 0) {
                try work.siblings.append(world.alloc, .{ .parent = original, .layer = child_id, .damage = carry });
            } else if (i != 0) {
                _ = try sibling(world, shot, original, child_id);
            } else {
                try bloon.degrade(&world.bloons.items[task.index], world, child_id, false);
                if (carry > 0) work.current = .{ .index = task.index, .damage = carry };
            }
        }
    }
    // Bloon.Degrade (12f0160) dispatches BloonDestroy (13098b0)
    // once when the complete damage result has no surviving states.
    if (world.data.weapons[slot].marks and world.bloons.items[target].hp == 0) {
        for (world.bloons.items[first_child..]) |child| {
            if (child.hp != 0) break;
        } else for (world.data.weapons[0..world.data.firing], 0..) |origin, i| {
            if (origin.owner == world.data.weapons[slot].owner and origin.controller) {
                world.cycles[i].timing.heat -|= 1;
                break;
            }
        }
    }
    // UpdateDamageResult (1308e40) collapses the surviving states
    // after distributing the hit, including a regrown split.
    if (outgoing.lift != null and regrown_origin) {
        for (world.bloons.items[first_child..]) |*child| {
            if (child.hp == 0) continue;
            const extra = world.data.layers[child.layer];
            cycle.pops += extra.total_layers;
            if (!child.unpaid and extra.number < source.number -| outgoing.restored) {
                cycle.damage += child.hp + extra.below;
                cash += extra.total_cash;
                paid += extra.total_layers;
            }
            child.hp = 0;
        }
    }
    // RecieveDamage (12f43d0) passes damageUsed to OnBloonDamaged
    // (12f5d20), independently of the non-regrow credit for all siblings.
    // Apply the cap once per damage call, including Galvanized's stun.
    const momentum = world.data.weapons[slot].momentum;
    if (momentum != model.none) world.momentum[momentum].hit(used);
    if (birth != model.none) finishZombie(world, target, first_child, source_layer, birth);
    if (cycle.pops != before) {
        const root = &world.bloons.items[target];
        if (root.hp != 0 and world.data.layers[root.layer].circles.len != 0)
            world.collisionAxis(root.layer).* = root.axis;
        try status.publish(world, root, false);
    }
    // SpawnChildren.CreatedChildren (1362320) publishes only surviving
    // branches. A sibling consumed during this damage transaction never
    // occupies a factory slot. A later hit on a published sibling does.
    if (first_child != world.bloons.items.len) {
        var end = first_child;
        for (world.bloons.items[first_child..], first_child..) |*child, i| {
            if (child.hp == 0) continue;
            if (regrown_origin) child.unpaid = true;
            try world.process_list.registerBloon(child.id, end);
            if (child.trance != null) try world.process_list.register(.{ .trance = child.id });
            try world.targets.charges.spawn(world, end, child.id, outgoing.id);
            // CreatedChildren (1362320) only copies to surviving actors.
            // Their first ProcessMute (1276ef0) is next tick.
            if (child.sky.len != 0) {
                if (child.sky[0].stunned > world.clock) child.sky[0].stunned +|= 1;
                try @import("../towers/sky.zig").inheritStages(world, child);
                if (child.sky[0].chill.until > world.clock) if (world.process_list.chill_costs.get(outgoing.id)) |cost| {
                    // ChilledBehavior.Initialise (13212c0) starts a
                    // fresh lifetime at the copied stage.
                    child.sky[0].chill.until = world.clock +| cost.duration;
                    try world.process_list.chill_costs.put(world.alloc, child.id, cost);
                };
            }
            if (outgoing.wind_step == 0 or !world.process_list.winds.contains(outgoing.id))
                try status.publishFrom(world, child, true, outgoing.id);
            if (end != i) world.bloons.items[end] = child.*;
            world.record(.split, shot, end, end, null, null);
            end += 1;
        }
        world.bloons.items.len = end;
    }
    // Bloon.Degrade (12f0160) sends one event for the damage result,
    // followed by destruction only when no states survive.
    if (cycle.pops != before and (a.value(.sky).len != 0 or world.data.weapons[slot].sky != null)) if (shot) |projectile| {
        const destroyed = world.bloons.items[target].hp == 0 and first_child == world.bloons.items.len;
        if (destroyed and world.data.weapons[projectile.weapon].sky != null) @import("../towers/sky.zig").hit(world, projectile.weapon, &outgoing, true);
        if (a.value(.sky).len != 0 and projectile.attack == payload) try @import("../towers/sky.zig").degraded(world, projectile, &outgoing, a.value(.sky), destroyed);
    };
    if (world.aircraft.len != 0 and cycle.pops != before) {
        const destroyed = world.bloons.items[target].hp == 0 and first_child == world.bloons.items.len;
        @import("../towers/air/hover.zig").popped(world, &outgoing, destroyed);
    }
    // Bloon.Degrade (12f0160) clears childrenCreatedOut, even on a
    // nonlethal hit. Subsequent attachments cascade only to this split.
    if (world.process_list.track_splits) {
        if (first_child < world.bloons.items.len) {
            try world.process_list.splits.put(world.alloc, outgoing.id, .{
                .first = world.bloons.items[first_child].id,
                .end = world.next_bloon,
            });
        } else _ = world.process_list.splits.remove(outgoing.id);
    }
    // SpawnChildren.CreatedChildren (1362320) returns immediately for
    // zero final states. The stepper's intermediate layers never replace
    // the dead object's model, which retained Targets can still read.
    if (first_child == world.bloons.items.len and world.bloons.items[target].hp == 0)
        world.bloons.items[target].layer = source_layer;
    if (first_child != world.bloons.items.len) {
        spread(world, target, first_child);
        for (world.bloons.items[first_child..]) |*child| try bloon.enterZones(child, world);
        const parent = &world.bloons.items[target];
        if (parent.gliding) for (world.bloons.items[first_child..]) |*child| {
            try @import("../boss/portal.zig").inherit(world, child);
        };
        if (parent.sky.len != 0 and parent.wind_step == 0) {
            try @import("../towers/sky.zig").applyWind(world, parent);
            if (parent.wind_step != 0) for (world.bloons.items[first_child..]) |*child| {
                child.pos = parent.pos;
                child.altitude = parent.altitude;
                try @import("../towers/sky.zig").applyWind(world, child);
            };
        } else if (parent.wind_step != 0) if (world.process_list.winds.get(parent.id)) |wind| {
            // CreatedChildren (1362320) sets the path before copying
            // the active Wind. MoveWithWind.Attatched (135a3e0) runs
            // before the copied damage delegates on the next pass.
            for (world.bloons.items[first_child..]) |*child| {
                try @import("impact.zig").attachWind(world, child, wind);
                try status.publishFrom(world, child, true, outgoing.id);
            }
        };
        // Zoned.BehaviorCreated (29aa960) samples the final transform
        // in CamoBlockZone.BloonEnterZone (1030500), including wind.
        for (world.data.zones) |zone| if (zone.camo_block) {
            for (world.bloons.items[first_child..]) |*child| {
                if (zone.pos.sub(child.pos).len2() <= zone.radius * zone.radius) child.revealed = true;
            }
        };
        if (parent.held_by != model.none) {
            for (world.bloons.items[first_child..]) |*child| {
                if (child.hp > 0) try @import("../towers/scrapper.zig").inherit(&world.scrappers[parent.held_by], world, parent.id, child);
            }
        }
    }
    if (cycle.pops != before and outgoing.sky.len != 0)
        try @import("../towers/sky.zig").applyWind(world, &world.bloons.items[target]);
    // DelayBloonChildrenSpawning.Collide (fdd4b0). Spawn descendants
    // now for layer and cash accounting, then move them from the emitter.
    const held = a.value(.hold) > 0 and cycle.pops != before and shot != null;
    if (after.len > 0 or held) {
        // Freeze.Collide (fe4020) checks the host once, before the
        // freeze itself can change its properties. AddMutator then
        // forwards that result to every newly created sibling.
        const host = &world.bloons.items[target];
        const immune = host.properties(world.data.layers[host.layer]) & a.immune != 0;
        if (host.hp == 0 and !immune) try world.targets.charges.afterDeath(world, outgoing.id, after);
        var i: usize = target;
        while (i < world.bloons.items.len) : (i = if (i == target) first_child else i + 1) {
            const b = &world.bloons.items[i];
            if (b.hp > 0) {
                if (held) {
                    b.squeeze_until = world.tick +| a.value(.hold);
                    try world.process_list.squeeze_immunity.put(world.alloc, b.id, a.value(.hold));
                    b.invulnerable = true;
                    // PatsBigSqueezeWind.Initialise (135b440) only sets
                    // X and Y. The reused entity keeps the blimp height.
                    b.pos = world.data.weapons[slot].pos;
                }
                for (after) |id| {
                    if (immune and world.data.effects[id].kind == .FreezeModel) continue;
                    try status.attachAfterShot(world, b, id, slot, if (shot) |p| p.elapsed else 0, a, i != target);
                }
            }
        }
    }
    if (world.corvus) |*manager| {
        if (a.has(.mana) and cycle.damage > dealt) manager.add(@intCast(@min(800, cycle.damage - dealt)));
        if (cycle.pops != before and manager.haunted_mana != null) for (rewards) |e| {
            if (world.data.effects[e.spec].haunt) |rule| try @import("../towers/heroes/corvus.zig").popped(manager, world, rule, hit_position, hit_height);
        };
    }
    // DistributeCash.PostDegrade (1328e30) scales the complete damage
    // result by round income before applying Syphon Funding, then Trojan.
    const wave_income = world.waveIncome(outgoing.wave);
    const income = wave_income orelse world.data.pop_income;
    if (cash != 0 and world.economy.increases.len != 0) world.economy.increase(world, slot, paid, income);
    const payment = cash * (wave_income orelse world.data.weapons[slot].income) * multiplier + additive * world.data.economy.multiplier;
    // DistributeCash.PostDegrade (1328e30) goes straight to AddSharedCash
    // when the firing tower is destroyed, bypassing its float subtotal.
    if (sentry != model.none and active_sentry == null) {
        world.economy.receive(world, payment);
    } else if (active_sentry == null or world.sentries.items[active_sentry.?].expires > world.tick) {
        // UpdateStagedCash (bfc570) skips a tower destroyed between
        // collision and settlement, losing this turn's subtotal.
        try world.economy.creditPop(world, slot, spirit, sentry, payment);
    }
    var payout: f64 = 0;
    // ProjectileCreateShieldOnPop.OnBloonDegrade (ff7b20) pays for
    // degrades rather than damage, capped independently of mana shield.
    if (a.get(.shield_on_pop)) |q| if (world.data.allow_extra_shield and shot != null and cycle.pops != before) {
        const gain = @as(f64, @floatFromInt(cycle.pops - before)) * @as(f64, @floatFromInt(q[0]));
        const next = @min(@as(f64, @floatFromInt(q[1])), world.extra_shield + gain);
        world.shield += next - world.extra_shield;
        world.extra_shield = next;
    };
    if (world.map_counters.len != 0 and cycle.pops != before)
        @import("../maps/map_fire.zig").popped(world, hit_position, @intCast(cycle.pops - before));
    if (world.data.graves.len != 0 and cycle.pops != before and world.process_list.necro_zone.contains(outgoing.id))
        @import("../towers/necro.zig").credit(world, hit_position, @intCast(cycle.pops - before));
    if (a.has(.trap) and shot != null) {
        const rate = if (a.get(.trap).?.scatter != null) 1 else income;
        shot.?.motion.trap_cash += @as(f32, @floatFromInt(paid)) * rate;
    }
    if (shot) |p| if (p.motion.hook) |hook| {
        // GiveCashOnPop.PreDegrade (132eeb0) credits non-regrown layers.
        if (cash != 0 and hook.bonus != 0 and !world.data.weapons[slot].sold) {
            const extra = @as(f32, @floatFromInt(paid)) * income * hook.bonus * world.data.economy.multiplier;
            cycle.earned += extra;
            payout += extra;
        }
    };
    for (rewards) |e| {
        const reward = world.data.effects[e.spec].reward orelse continue;
        if (world.primordial != null or world.data.weapons[e.weapon].sold or cash == 0 and reward[0] == 0) continue;
        const extra = reward[0] + (@as(f32, @floatFromInt(paid)) * income) * reward[1];
        if (extra > 0) {
            const credit = extra * world.data.economy.multiplier;
            world.cycles[e.weapon].earned += credit;
            payout += credit;
        }
    }
    if (payout != 0) world.economy.receive(world, payout);
    if (cycle.pops != before and rewards.len != 0 and world.bloons.items[target].hp != 0)
        try status.finishSplit(world, target, &outgoing, first_child);
}

// SpawnChildren.CreatedChildren (1362320) reuses the first survivor and
// instantiates only the final sibling states. Zombie.PostDegrade (137a660)
// retains one tombstone when the complete transaction leaves no survivors.
fn finishZombie(world: *World, target: usize, first_child: usize, source: u32, birth: u32) void {
    const root = &world.bloons.items[target];
    var survivor = root.hp != 0;
    for (world.bloons.items[first_child..]) |*child| {
        if (child.hp == 0) continue;
        child.revive_as = if (survivor) world.data.layers[child.layer].revive_as else birth;
        survivor = true;
    }
    if (!survivor) {
        root.revive_as = birth;
        root.tombstone(source, world.data.layers[source].revive_frames);
    }
}

fn spread(world: *World, target: usize, first_child: usize) void {
    const children = world.bloons.items[first_child..];
    const root_alive = world.bloons.items[target].hp > 0;
    var alive: u32 = @intFromBool(root_alive);
    for (children) |child| alive += @intFromBool(child.hp != 0);
    if (alive == 0) return;
    const gap = @min(@as(f32, 8.6), @as(f32, 26.7) / @as(f32, @floatFromInt(alive)));
    var order: f32 = if (root_alive) 1 else 0;
    for (children) |*child| {
        if (child.hp == 0) continue;
        // CreatedChildren (1362320) calls SetPath (12f4c10) with the
        // displaced distance. Even a stunned child starts on that heading.
        child.distance = @max(0, child.distance - order * gap);
        const path = world.data.paths[child.path];
        const layer = world.data.layers[child.layer];
        // CreatedChildren (1362320) restores all three coordinates
        // after SetPath when the parent was carried off the track.
        child.altitude = if (child.offTrack()) world.bloons.items[target].altitude else null;
        if (!child.offTrack()) child.pos = path.point(world.caches[child.path], child.distance);
        if (layer.circles.len != 0) {
            child.orient(path.heading(child.distance));
            world.collisionAxis(child.layer).* = child.axis;
        }
        child.affect(path, layer);
        order += 1;
    }
}
