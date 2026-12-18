//! Validate the complete input before consuming a charge. Immediate attacks
//! use the same weapon and damage paths as a scheduled attack.
const std = @import("std");
const match = @import("../../sim/match.zig");
const Match = match.Match;
const Tower = match.Tower;
const casting = @import("casting.zig");
const Slot = casting.Slot;
const ability = @import("ability.zig");
const money = @import("../../economy/economy.zig");
const grant = @import("../grants.zig");
const within = @import("../support.zig").within;

pub fn validate(m: *const Match, t: *const Tower, s: *const Slot, q: match.Action) !?*const Tower {
    if (!s.spec.supported()) return error.UnsupportedAbility;
    if (!s.usable(m)) return error.AbilityUnavailable;
    if (s.needsTower()) {
        const moving = s.effect(.redeploy) != null;
        if (q.points != @as(u32, @intFromBool(moving))) return error.InvalidAbilityTarget;
        const target = m.tower(q.target) orelse return error.InvalidAbilityTarget;
        if (!s.accepts(m, target)) return error.InvalidAbilityTarget;
        if (moving) _ = m.location(target.shop, q.pos, target.id) orelse return error.InvalidPlacement;
        return target;
    }
    if (s.effect(.comortarated) != null) {
        if (q.points != 1 or q.target != -1) return error.InvalidAbilityTarget;
    } else if (s.effect(.deployCargo) != null) {
        if (q.points != 1 or q.target != -1) return error.InvalidAbilityTarget;
        _ = @import("../air/door_gunner.zig").site(m, t, q.pos) orelse return error.InvalidPlacement;
    } else if (s.effect(.sequence)) |e| {
        if (q.points != 1 or q.target != -1) return error.InvalidAbilityTarget;
        _ = @import("../engineer.zig").site(e.sequence, m, s.sequence, q.pos) orelse return error.InvalidPlacement;
    } else if (s.effect(.carpet)) |e| {
        if (q.points != 2 or q.target != -1 or !e.carpet.accepts(q.pos, q.second)) return error.InvalidAbilityTarget;
    } else if (s.effect(.mine)) |e| {
        if (q.points != 1 or q.target != -1) return error.InvalidAbilityTarget;
        _ = @import("../mines.zig").site(e.mine, m, q.pos) orelse return error.InvalidPlacement;
    } else if (s.effect(.shift)) |e| {
        if (q.points != 1 or q.target != -1) return error.InvalidAbilityTarget;
        if (e.shift.local and !within(t.pos, q.pos, t.range)) return error.OutsideRange;
        _ = m.location(t.shop, q.pos, t.id) orelse return error.InvalidPlacement;
    } else if (q.points != 0 or q.target != -1) return error.UnexpectedAbilityTarget;
    return null;
}

pub fn scrapCash(m: *Match, t: *Tower) void {
    const state = @import("../scrapper.zig").forTower(m, t.id) orelse return;
    const spec = if (m.profile(t).scrapper) |*s| s else return;
    const credit = @import("../scrapper.zig").convert(state, spec) orelse return;
    t.earned += credit.earned;
    m.receive(credit.earned * m.data().setup.economy.multiplier);
    m.receive(credit.returned);
}

fn loan(m: *Match, t: *Tower, amount: f32, rate: f32) !void {
    const next = if (rate > 0) try m.storage.allocator().alloc(money.Loan, m.loans.len + 1) else null;
    const value = amount * m.data().setup.economy.multiplier;
    t.earned += value;
    m.receive(value);
    if (next) |list| {
        @memcpy(list[0..m.loans.len], m.loans);
        list[m.loans.len] = .{ .owner = t.id, .amount = amount, .rate = rate, .collected = 0 };
        m.loans = list[0 .. m.loans.len + 1];
    }
}

pub fn use(m: *Match, q: match.Action) !void {
    const s = m.abilities.get(q.id) orelse return error.UnknownAbility;
    const t = m.tower(s.owner) orelse return error.MissingAbilityOwner;
    const target = try validate(m, t, s, q);
    const owner = t.id;
    const linked = s.spec.linked;
    try apply(m, t, s, target, q.pos, q.second, false);
    // ActivateAbilitiesOnAbility (1128840) excludes the source. Linked
    // activations consume their own cooldown without recursively relinking.
    for (linked) |name| for (m.abilities.slots.items) |*other| {
        if (other.owner == owner or !std.mem.eql(u8, name, other.spec.name) or !other.usable(m)) continue;
        if (other.effect(.drops) == null) continue;
        const ally = m.tower(other.owner) orelse continue;
        try apply(m, ally, other, null, ally.pos, .{}, false);
    };
}

pub fn apply(m: *Match, t: *Tower, s: *Slot, target: ?*const Tower, point: @import("../../core/track.zig").Vec, second: @import("../../core/track.zig").Vec, automatic: bool) !void {
    s.consume(m, automatic);
    if (m.data().setup.encounters.len != 0) @import("../../boss/heat.zig").ability(m, t.shop, s.timer.cooldown);
    if (m.profile(t).beacon != null) t.beacon_uses +|= 1;
    m.dirty = true;
    var refresh = false;
    var immediate = false;
    for (s.spec.effects) |*e| switch (e.*) {
        .tech => try @import("../../powers/techbot.zig").activate(m, t),
        .comortarated => @import("aim_abilities.zig").barrage(m, point),
        .rupture => |q| t.forest.?.activate(q),
        .emergency => {
            try @import("aim_abilities.zig").toggle(m, e);
            refresh = true;
        },
        .primordial => |q| {
            m.primordial = if (m.primordial != null) null else .{ .owner = t.id, .spec = q };
            refresh = true;
        },
        .eclipse => |p| s.timer.until = m.clock +| p.duration,
        .flight => |p| {
            t.pursuit = true;
            s.timer.until = m.clock +| p.duration;
            try grant.put(m, t.id, e, p.duration);
            refresh = true;
        },
        .swarm => |*fleet| {
            s.timer.until = m.clock +| fleet.unit.duration;
            s.swarm = .{ .fleet = fleet, .expires = s.timer.until };
        },
        .sequence => |q| try @import("../engineer.zig").launch(q, m, t, s, point),
        .mine => |p| {
            const site = @import("../mines.zig").site(p, m, point) orelse return error.InvalidPlacement;
            s.mine = .{ .due = m.tick +| @max(1, p.delay), .pos = point, .height = site.height, .attack = p.attack };
        },
        .blast => |p| {
            s.timer.until = m.clock +| p.duration;
            const blast = @import("../mines.zig").Blast{ .owner = t.id, .until = s.timer.until, .rules = p };
            @import("../mines.zig").apply(blast, &m.world.?);
        },
        .totem => |p| {
            t.totem = t.pointer.point orelse try @import("../supply.zig").defaultPoint(&m.world.?, t.pos, t.range);
            t.totem_end = m.clock +| p.duration;
            s.timer.until = t.totem_end;
            refresh = true;
        },
        .sacrifice => return @import("../heroes/adora.zig").sacrifice(m, t, target.?, e),
        .blade => |q| s.blade = try @import("blades.zig").startBlades(q, m, t),
        .redeploy => |p| {
            try @import("../air/redeploy.zig").begin(m, t, target.?, point, p.duration);
            @import("../air/door_gunner.zig").linkCooldown(m, t.id, false);
        },
        .doorGunner => @import("../air/door_gunner.zig").pickup(t, target.?),
        .deployCargo => try @import("../air/door_gunner.zig").deploy(m, t, point),
        .summon => |*unit| try @import("../subtower.zig").summon(m, t, unit),
        .loan => |b| try loan(m, t, b.amount, b.rate),
        .scrapCash => scrapCash(m, t),
        .pause => |p| {
            s.timer.until = m.clock +| p.duration;
            // AbilityCreateTower.Process (1122660) resumes the summoner
            // after its weapons have already skipped the expiry tick.
            s.pause = s.timer.until +| @as(u32, @intFromBool(s.effect(.summon) != null));
            // PauseAllOtherAttacks.Process (117fe60) removes a positive
            // lifespan on its first turn. Big Squeeze's child hold and
            // ability timer continue independently of the attack pause.
            if (s.effect(.attack)) |attack| for (attack.attack.group) |part| {
                if (m.data().setup.attacks[part.attack].has(.hold)) s.pause = m.clock +| 2;
            };
            s.pause_abilities = !p.excludeAbilities;
        },
        .shift => |p| s.shift = .{ .due = m.tick +| p.duration, .point = point, .attack = p.attack },
        .relief => {},
        .warcry => |p| s.warcry = .{ .due = m.tick +| 1, .end = m.tick +| p.duration, .pos = t.pos, .height = t.terrain.height },
        .syphon => |p| s.timer.until = m.clock +| p.duration,
        .immunity => |p| s.timer.until = m.clock +| p.duration,
        .attack => |*p| {
            s.launch(m, p);
            immediate = immediate or p.processNow or p.once;
        },
        .ammo => |p| s.supply_due = m.tick +| @max(1, p.delay),
        .transform => |p| t.transform_at = m.tick +| p.delay,
        .burial => |p| try s.wave.burial(m, t, p),
        .cascade => |p| try s.wave.cascade(m, t, p),
        .syphonMana, .battlecry, .carpet, .spikeageddon, .finalStrike, .singleOut, .metamorphosis, .rebirth, .pulse, .missile, .barrage, .grapple, .drops, .bounty, .lives, .damageAll => immediate = true,
        else => {
            switch (e.*) {
                .turbo => |p| if (p.block) {
                    s.timer.until = m.clock +| p.duration;
                },
                .overcharge => |q| s.timer.until = m.clock +| ((q.max - 1) / q.decay + 1) *| q.step,
                .light => |p| s.timer.until = m.clock +| p.duration,
                .frostbite => |p| {
                    s.timer.until = m.clock +| p.duration;
                    @import("../frost.zig").resetFragments(m, m.clock -| 1);
                },
                .shells => |p| s.timer.until = m.clock +| p.duration,
                .pointer => |p| s.timer.until = m.clock +| p.duration,
                .arms => |p| s.timer.until = m.clock +| p.duration,
                .zone => |p| if (p.follow) {
                    s.timer.until = @max(s.timer.until, m.clock +| p.duration);
                },
                else => {},
            }
            // Naval Tactics reaches existing carrier weapons after their
            // first process pass (ActivateTowerSupportZone.Activate 1145400).
            if (e.* == .zone and e.zone.water) {
                s.naval_due = m.tick +| 2;
                continue;
            }
            try grant.apply(m, t, target, e);
            if (e.* == .zone) {
                m.abilities.pending_zone = true;
            } else refresh = true;
        },
    };
    if (refresh) m.refresh();
    if (!immediate) return;
    try m.ensureBound();
    const w = &m.world.?;
    const owner = casting.primary(w.data.weapons[0..w.data.firing], t.id);
    for (s.spec.effects) |*e| switch (e.*) {
        .syphonMana => |q| if (w.corvus) |*manager| @import("../heroes/corvus.zig").syphon(manager, w, t.range, q.percent),
        .battlecry => {
            // ActivateNearbyOnLeakAbilitiesOnAbility (1141330) sends
            // loss callbacks without deducting health or shield.
            try ability.triggerNearby(w, .pre, t.pos, t.range);
            try ability.triggerNearby(w, .leak, t.pos, t.range);
            try ability.triggerNearby(w, .lost, t.pos, t.range);
            try w.flush();
        },
        .spikeageddon => |q| {
            var volley = q;
            volley.attack = try @import("../paragon.zig").payload(m, t, q.attack);
            try @import("spikeageddon.zig").start(w, owner orelse return error.MissingAbilityWeapon, volley);
        },
        .carpet => |q| {
            var run = q;
            run.attack = try @import("../paragon.zig").payload(m, t, q.attack);
            w.carpet = @import("../air/carpet.zig").begin(w, owner orelse return error.MissingAbilityWeapon, point, second, run);
        },
        .finalStrike => |q| {
            var spec = q;
            spec.attack = try @import("../paragon.zig").payload(m, t, q.attack);
            w.strike = .{ .owner = t.id, .slot = owner orelse return error.MissingAbilityWeapon, .due = w.clock +| q.delay, .spec = spec };
        },
        .singleOut => |*q| try @import("../sniper.zig").begin(w, owner orelse return error.MissingAbilityWeapon, q),
        .metamorphosis => |q| if (w.magus) |*sorcerer| sorcerer.morph(w.clock, q.cost),
        .rebirth => |q| if (w.magus) |*sorcerer| {
            var spec = q;
            spec.zombie = try @import("../paragon.zig").payload(m, t, q.zombie);
            spec.explosion = try @import("../paragon.zig").payload(m, t, q.explosion);
            try @import("../magus.zig").rebirth(sorcerer, w, owner orelse return error.MissingAbilityWeapon, spec, t.range);
        },
        .pulse => |attack| {
            try @import("../frost.zig").emit(w, owner orelse return error.MissingAbilityWeapon, attack, t.pos, t.terrain.height);
            try w.flush();
        },
        .missile => |id| try @import("../../combat/missile.zig").fire(w, owner orelse return error.MissingAbilityWeapon, id, t.camo),
        .barrage => |*p| try @import("barrage.zig").fire(p, w, owner orelse return error.MissingAbilityWeapon),
        .grapple => |*p| try @import("../grapple.zig").fire(p, w, owner orelse return error.MissingAbilityWeapon, t.camo),
        .drops => |items| for (items) |drop| try @import("../../economy/resupply.zig").send(drop, w, owner orelse return error.MissingAbilityWeapon),
        .lives => |b| money.Economy.addLives(w, b.amount),
        .bounty => |b| {
            const spec = try casting.bounty(m, t, b, w.alloc);
            ability.pay(spec, w, owner orelse return error.MissingAbilityWeapon);
        },
        .damageAll => |p| try ability.firePulse(p, w, owner orelse return error.MissingAbilityWeapon),
        .attack => |p| if (p.processNow or p.once) {
            const count = w.fires.items.len;
            const next_shot = w.next_shot;
            try ability.fire(w, s.run.?.key);
            w.fire_count += w.fires.items.len - count;
            if (next_shot != w.next_shot and owner != null) for (p.group) |part| {
                const scrap = w.attack(part.attack).get(.scrap) orelse continue;
                const id = w.data.weapons[owner.?].scrapper;
                if (scrap.preload < 0 and id < w.scrappers.len) w.scrappers[id].scrap = 0;
            };
        },
        else => {},
    };
    // Match.harvest saves the supplier cursor before State.harvest
    // retires even an immediate, zero-duration attack.
    try m.harvest(w);
}
