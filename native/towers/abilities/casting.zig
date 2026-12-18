//! Long-lived ability slots use model keys through upgrades. Tower IDs,
//! ability IDs and transient weapon indices are distinct namespaces.
const std = @import("std");
const match = @import("../../sim/match.zig");
const Match = match.Match;
const Tower = match.Tower;
const model = @import("../../catalog/model.zig");
const graph = @import("../../catalog/catalog.zig");
const World = @import("../../sim/world.zig").World;
const powers = @import("../../powers/powers.zig");
const ability = @import("ability.zig");
const grant = @import("../grants.zig");
const Allocator = std.mem.Allocator;
const Vec = @import("../../core/track.zig").Vec;
const none = model.none;
const Tag = std.meta.Tag(powers.Effect);
const gunner = @import("../air/door_gunner.zig");
const Run = struct {
    attack: *const powers.Attack,
    start: u32,
    created: u32,
    key: u32,
    scrap: ?f32 = null,
    end: u32,
};

fn same(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub const Slot = struct {
    id: i64,
    owner: i64,
    tier: u32,
    spec: *const powers.Spec,
    timer: ability.Timer,
    run: ?Run = null,
    next_interval: u32 = 0,
    next_critical: u32 = 0,
    swarm: ?@import("../air/drones.zig").Swarm = null,
    wave: @import("../frost.zig").Wave = .{},
    mine: ?@import("../mines.zig").Pending = null,
    incoming: ?@import("../engineer.zig").Incoming = null,
    sequence: u32 = 0,
    supply_due: ?u32 = null,
    naval_due: ?u32 = null,
    toggled: bool = true,
    blade: ?@import("blades.zig").Active = null,
    pause: u32 = 0,
    pause_abilities: bool = false,
    shift: ?struct { due: u32, point: Vec, attack: u32 } = null,
    warcry: ?@import("../heroes/warcry.zig").Active = null,

    fn init(id: i64, t: *const Tower, spec: *const powers.Spec) Slot {
        const duration = if (t.paragon) |p| @as(u32, @intFromFloat(@max(0, spec.cooldown * p.scale.interval * 60))) else spec.frames();
        const frames: f32 = @floatFromInt(duration);
        return .{ .id = id, .owner = t.id, .tier = t.tier(), .spec = spec, .toggled = spec.toggle orelse true, .timer = .{
            .remaining = if (spec.reset) frames else if (spec.startReady) 0 else frames * 0.33,
            .cooldown = duration,
            .extra = spec.extra,
            .charges = 0,
            .enabled = spec.enabled,
            .bonus = spec.scale,
            .overfill = spec.overfill,
        } };
    }

    fn update(slot: *Slot, t: *const Tower, spec: *const powers.Spec) void {
        if (slot.spec == spec and slot.tier == t.tier()) return;
        const timer = &slot.timer;
        const fraction = if (timer.remaining > 0 and timer.cooldown > 0) timer.remaining / @as(f32, @floatFromInt(timer.cooldown)) else 0;
        timer.cooldown = spec.frames();
        const frames: f32 = @floatFromInt(timer.cooldown);
        timer.remaining = if (spec.reset and t.tier() > slot.tier) frames else frames * fraction;
        timer.extra = spec.extra;
        timer.charges = @min(timer.charges, timer.extra);
        timer.enabled = spec.enabled;
        timer.overfill = spec.overfill;
        slot.spec = spec;
        slot.tier = t.tier();
    }

    pub fn effect(slot: *const Slot, kind: Tag) ?*const powers.Effect {
        for (slot.spec.effects) |*e| if (std.meta.activeTag(e.*) == kind) return e;
        return null;
    }

    pub fn active(slot: *const Slot, m: *const Match) bool {
        if (slot.warcry != null or slot.blade != null or slot.wave.pending()) return true;
        if (slot.effect(.rupture) != null) if (m.tower(slot.owner)) |t| if (t.forest) |*plant| return plant.state.explosion != null;
        if (slot.effect(.redeploy) != null or slot.effect(.doorGunner) != null or slot.effect(.deployCargo) != null) if (m.tower(slot.owner)) |t| {
            if (t.trip) |trip| {
                if (slot.effect(.doorGunner) != null) return trip.gunner();
                if (slot.effect(.deployCargo) != null) return trip.stage == .deploy;
                return !trip.gunner();
            }
        };
        if (slot.effect(.carpet) != null and m.world != null and m.world.?.carpet != null) return true;
        if (slot.incoming != null) return true;
        if (slot.effect(.finalStrike) != null and m.world != null and m.world.?.strike != null) return true;
        if (slot.effect(.singleOut) != null and m.world != null and m.world.?.single_out != null) return true;
        if (slot.effect(.ammo) != null) for (m.towers.items) |*t| {
            if (t.magazine) |mag| if (mag.source == slot.owner) return true;
        };
        if (slot.swarm != null or slot.timer.until > m.clock or m.abilities.shifting(slot.owner)) return true;
        if (slot.run) |run| if (run.attack.phases.len != 0) return true;
        if (slot.effect(.loan)) |e| if (e.loan.rate != 0) {
            for (m.loans) |loan| if (loan.owner == slot.owner) return true;
        };
        return false;
    }

    // Ability.IsReady (1126900). The readiness flag is distinct from
    // CanUseAbility, which also asks each attached action about its targets.
    pub fn ready(slot: *const Slot, m: *const Match) bool {
        return slot.isReady(m, false);
    }

    fn isReady(slot: *const Slot, m: *const Match, automatic: bool) bool {
        const s = slot.spec;
        if (m.tower(slot.owner)) |tower| if (tower.paragon) |p| if (p.ready > m.tick) return false;
        const t = slot.timer;
        return t.enabled and !slot.active(m) and (automatic or t.remaining <= 0 or t.charges != 0) and
            m.lives > s.cost and (m.active or s.between) and (s.roundLimit <= 0 or t.uses_round < s.roundLimit) and
            (s.gameLimit <= 0 or t.uses_game < s.gameLimit) and !(s.restricted and m.frame >= 10800);
    }

    fn hasTarget(slot: *const Slot, m: *const Match, t: *const Tower, attack: *const powers.Attack) bool {
        const w = if (m.world) |*world| world else return false;
        for (attack.group) |part| {
            // ActivateAttack.CanUseAbility (1129f80) checks
            // AttackModel.fireWithoutTarget at offset 0x5d first.
            if (part.unconditional) return true;
            const a = w.attack(part.attack);
            if (part.mode == .Track) {
                if (@import("../supply.zig").hasSegment(w, t.pos, a.reach, if (a.through) null else t.terrain.height)) return true;
            } else {
                const item = model.Weapon{ .owner = slot.owner, .attack = part.attack, .mode = part.mode, .pos = t.pos, .height = t.terrain.height, .income = 1, .ready = 0 };
                if (@import("../../bloons/bloon.zig").select(w, item, a, null, null) != null) return true;
            }
        }
        return false;
    }

    // ShowInAbilityMenu (11609e0, 115cb30, 1188cb0). Keep hidden
    // slots allocated so switching the visible controls preserves IDs.
    pub fn visible(slot: *const Slot, m: *const Match) bool {
        if (!slot.toggled or slot.spec.hidden or (slot.spec.pet != null and !slot.timer.enabled)) return false;
        const tower = m.tower(slot.owner) orelse return false;
        if (tower.passenger) return false;
        if (slot.effect(.emergency) != null) return @import("aim_abilities.zig").available(m);
        if (slot.effect(.deployCargo) != null) return gunner.cargo(m, tower) != null;
        if (slot.effect(.doorGunner) != null or slot.effect(.redeploy) != null)
            return tower.trip == null or !tower.trip.?.gunner();
        return true;
    }

    pub fn usable(slot: *const Slot, m: *const Match) bool {
        return slot.ready(m) and slot.canUse(m);
    }

    fn canUse(slot: *const Slot, m: *const Match) bool {
        const s = slot.spec;
        if (!slot.toggled or m.phase != .playing or s.passive.len != 0 or !s.supported()) return false;
        if (slot.effect(.bounty)) |effect_spec| if (!effect_spec.bounty.canUse()) return false;
        const t = m.tower(slot.owner) orelse return false;
        if (t.morph != null or t.lifted or t.transform_at != 0 or @import("../../maps/maps.zig").blocked(m, t)) return false;
        if (m.data().setup.encounters.len != 0 and @import("../../boss/towers.zig").stunned(m, t)) return false;
        if (m.primordial != null and t.paragon == null and (slot.effect(.bounty) != null or slot.effect(.loan) != null or slot.effect(.drops) != null)) return false;
        if (slot.effect(.transform) != null and (m.profile(t).hero == null or m.profile(t).hero.?.form == null)) return false;
        for (s.blocked) |key| for (m.abilities.slots.items) |*other| {
            if (other.owner == t.id and same(other.spec.name, key) and other.active(m)) return false;
        };
        if (slot.effect(.emergency) != null and !@import("aim_abilities.zig").available(m)) return false;
        if (slot.effect(.rupture) != null and (t.forest == null or !t.forest.?.ready())) return false;
        if (slot.effect(.deployCargo) != null and (t.trip == null or t.trip.?.stage != .carried)) return false;
        if (slot.effect(.redeploy) != null or slot.effect(.doorGunner) != null or slot.effect(.sacrifice) != null) {
            if (t.trip != null) return false;
            for (m.towers.items) |*ally| {
                if (slot.accepts(m, ally)) break;
            } else return false;
        }
        for (s.effects) |*e| switch (e.*) {
            .blade => |q| {
                for (m.abilities.slots.items) |*other| if (other.owner == t.id and other.blade != null) return false;
                if (q.passes == 0 and @import("blades.zig").target(m, t) == null) return false;
            },
            .summon => |*unit| if (@import("../subtower.zig").locate(unit, m, t) == null) return false,
            .loan => if (m.data().setup.economy.multiplier == 0) return false,
            .biohack => |q| {
                for (m.towers.items) |*other| {
                    if (other != t and @import("../heroes/benjamin.zig").accepts(q, m, other)) break;
                } else return false;
            },
            .warcry => |q| if (!@import("../heroes/warcry.zig").available(q, m, t)) return false,
            .missile, .flight => {
                const w = if (m.world) |*world| world else return false;
                const slot_id = primary(w.data.weapons[0..w.data.firing], slot.owner) orelse return false;
                const air = w.data.weapons[slot_id].air;
                if (air == none or w.aircraft[air].jump != null) return false;
                if (e.* == .missile and !@import("../../combat/missile.zig").available(w, slot_id, e.missile, t.camo)) return false;
            },
            .barrage => {
                const w = if (m.world) |*world| world else return false;
                if (!@import("barrage.zig").available(w)) return false;
            },
            .primordial => |q| if (m.primordial == null and m.cash < q.minimum) return false,
            .sequence => if (!m.active) return false,
            .finalStrike => if (m.world == null or m.world.?.strike != null) return false,
            .singleOut => {
                const w = if (m.world) |*world| world else return false;
                if (!@import("../sniper.zig").available(w)) return false;
            },
            .metamorphosis, .rebirth => {
                const w = if (m.world) |*world| world else return false;
                const magus = w.magus orelse return false;
                if (magus.owner != slot.owner or w.clock < magus.phoenix_until or magus.mode == .DrainingOverTime) return false;
                if (e.* == .metamorphosis and magus.mana < e.metamorphosis.cost) return false;
            },
            .grapple => |*q| {
                const w = if (m.world) |*world| world else return false;
                if (!@import("../grapple.zig").available(q, w, t.camo)) return false;
            },
            .attack => |*q| if (q.require and !slot.hasTarget(m, t, q)) return false,
            .pointer, .artillery => {
                // CanUseAbility (1144790, 1149540). Before level 20,
                // Artillery Command needs at least one unready ability.
                const pointer = e.* == .pointer;
                const mask = if (pointer) e.pointer.towers else e.artillery.towers;
                for (m.towers.items) |*other| {
                    if (!grant.included(mask, other)) continue;
                    if (pointer or e.artillery.duration > 0) break;
                    for (m.abilities.slots.items) |*action| {
                        if (action.owner == other.id and !action.isReady(m, false)) break;
                    } else continue;
                    break;
                } else return false;
            },
            .arms => |q| if (!same(q.name, "HomelandDefense")) {
                // CanUseAbility (114d300) enumerates behaviors, not their targets.
                for (m.abilities.slots.items) |*other| if (other.effect(.arms) != null and other.timer.until > m.clock) return false;
            },
            .scrapCash => {
                const config = m.profile(t).scrapper orelse return false;
                if (config.cash_multiplier == 0) return false;
            },
            else => {},
        };
        return true;
    }

    pub fn points(slot: *const Slot) u32 {
        if (slot.effect(.carpet) != null) return 2;
        if (slot.effect(.deployCargo) != null or slot.effect(.comortarated) != null) return 1;
        return @intFromBool(slot.effect(.redeploy) != null or slot.effect(.shift) != null or slot.effect(.mine) != null or slot.effect(.sequence) != null);
    }

    pub fn needsTower(slot: *const Slot) bool {
        if (slot.effect(.doorGunner) != null) return true;
        return slot.effect(.sacrifice) != null or slot.effect(.overclock) != null or slot.effect(.takeAim) != null or slot.effect(.redeploy) != null;
    }
    pub fn accepts(slot: *const Slot, m: *const Match, t: *const Tower) bool {
        if (slot.effect(.doorGunner) != null) return gunner.accepts(m, t, slot.owner);
        if (slot.effect(.sacrifice) != null) return @import("../heroes/adora.zig").accepts(m, t);
        if (slot.effect(.redeploy) != null) return @import("../air/redeploy.zig").accepts(m, t);
        if (t.lifted) return false;
        if (slot.effect(.overclock)) |e| if (e.overclock.paragon > 0) {
            // Overclock.IsBanned (117efe0).
            const source = m.tower(slot.owner) orelse return false;
            return t.id != slot.owner and (t.paragon == null or source.shop != t.shop);
        };
        return t.paragon == null;
    }

    // Ability.Activate (11248c0) consumes extra charges before starting
    // the next full cooldown. Linked clocks do not consume extra charges.
    pub fn consume(slot: *Slot, m: *Match, automatic: bool) void {
        const t = &slot.timer;
        if (!automatic) {
            if (t.charges > 0) t.charges -= 1 else t.remaining = @floatFromInt(t.cooldown);
        }
        if (slot.effect(.relief)) |e| {
            t.cooldown_on_use = @as(f32, @floatFromInt(t.cooldown)) + if (e.relief.startDelayed) e.relief.delay else 0;
        }
        t.uses_round += 1;
        t.uses_game += 1;
        t.last_used = @intCast(m.tick);
        m.lives -= slot.spec.cost;
        for (m.abilities.slots.items) |*other| {
            if (other.owner == slot.owner and other.id != slot.id and slot.spec.toggle != null and other.spec.toggle != null) {
                other.timer.remaining = @floatFromInt(other.timer.cooldown);
                other.timer.uses_round = t.uses_round;
                other.timer.uses_game = t.uses_game;
            }
            if (other.owner == slot.owner) for (slot.spec.sharedWith) |key| {
                if (same(other.spec.key, key)) other.timer.remaining = @floatFromInt(other.timer.cooldown);
            };
            if (slot.spec.shared and other.spec.shared and same(slot.spec.name, other.spec.name))
                other.timer.remaining = @min(t.remaining, @as(f32, @floatFromInt(other.timer.cooldown)));
        }
    }

    pub fn launch(slot: *Slot, m: *Match, q: *const powers.Attack) void {
        slot.launchAt(m, q, m.tick, m.clock);
    }

    fn trackInterval(slot: *const Slot) ?*const powers.Attack {
        if (slot.spec.interval == 0 or slot.spec.effects.len != 1) return null;
        const attack = &(slot.effect(.attack) orelse return null).attack;
        return if (attack.group.len != 0 and attack.group[0].mode == .Track) attack else null;
    }

    fn launchAt(slot: *Slot, m: *Match, q: *const powers.Attack, tick: u32, clock: u32) void {
        const resume_at = m.abilities.paused(slot.owner, true);
        const key = m.abilities.serial;
        m.abilities.serial = (key +% 512) | 0x80000000;
        const end = if (q.phases.len != 0) none else @max(clock +| q.duration, resume_at) +| @as(u32, @intFromBool(q.once));
        slot.run = .{ .attack = q, .start = clock, .created = tick, .key = key, .end = end };
        if (m.world) |*w| if (primary(w.data.weapons[0..w.data.firing], slot.owner)) |index| {
            const machine = w.data.weapons[index].scrapper;
            if (machine < w.scrappers.len) slot.run.?.scrap = w.scrappers[machine].scrap;
        };
        if (q.duration > 0) slot.timer.until = clock +| q.duration;
    }
};

pub const State = struct {
    slots: std.ArrayList(Slot) = .empty,
    children: std.ArrayList(@import("../subtower.zig").Live) = .empty,
    overclock: ?grant.Zone = null,
    next_child: u32 = 0x10000000,
    grants: std.ArrayList(grant.Grant) = .empty,
    next: i64 = 1,
    serial: u32 = 0x80000000,
    pending_zone: bool = false,

    pub fn clone(self: *const State, a: Allocator) !State {
        var result = self.*;
        result.slots = try self.slots.clone(a);
        for (result.slots.items) |*s| s.wave = try s.wave.clone(a);
        result.children = try self.children.clone(a);
        for (result.children.items) |*c| c.patterns = try @import("../deployment.zig").clone(a, c.patterns);
        result.grants = try self.grants.clone(a);
        return result;
    }

    pub fn get(self: *const State, id: i64) ?*Slot {
        for (self.slots.items) |*s| if (s.id == id) return s;
        return null;
    }

    pub fn bind(self: *State, m: *Match, t: *const Tower, captured: []const powers.Captured) !void {
        const specs = m.profile(t).abilities;
        var i: usize = 0;
        existing: while (i < self.slots.items.len) {
            const s = &self.slots.items[i];
            if (s.owner == t.id) {
                for (specs) |*spec| if (same(s.spec.key, spec.key) or same(s.spec.counterpart orelse "", spec.name)) {
                    const left = s.timer.remaining;
                    const changing = !same(s.spec.key, spec.key);
                    s.update(t, spec);
                    if (changing) s.timer.remaining = left;
                    i += 1;
                    continue :existing;
                };
                _ = self.slots.orderedRemove(i);
            } else i += 1;
        }
        adding: for (specs) |*spec| {
            for (self.slots.items) |s| if (s.owner == t.id and same(s.spec.key, spec.key)) continue :adding;
            var new = Slot.init(self.next, t, spec);
            // An ability's attached weapon is initialised even before its
            // first cast. Its crit roll belongs to the ability slot.
            for (spec.effects) |effect| if (effect == .attack) {
                for (effect.attack.group) |part| {
                    const rules = m.data().setup.attacks[part.attack].get(.rules) orelse continue;
                    const crit = rules.critical orelse continue;
                    new.next_critical = m.rng.between(crit.lower, crit.upper + 1);
                }
            };
            for (captured) |c| {
                if (c.tower != t.id or !same(c.name, spec.name)) continue;
                if (c.active) return error.MissingAbilityDuration;
                const scale = if (spec.cooldown > 0) c.cooldown / spec.cooldown else 1;
                if (scale <= 0 or c.id == std.math.maxInt(i64) or self.get(c.id) != null) return error.InvalidAbilitySnapshot;
                new.id = c.id;
                new.timer.remaining = c.remaining * 60 / scale;
                new.timer.charges = c.charges;
                break;
            }
            self.next = @max(self.next, new.id + 1);
            try self.slots.append(m.storage.allocator(), new);
        }
    }

    pub fn toggle(self: *State, id: i64) !void {
        var found = false;
        for (self.slots.items) |*slot| {
            if (slot.owner != id or slot.spec.toggle == null) continue;
            slot.toggled = !slot.toggled;
            found = true;
        }
        if (!found) return error.NoToggle;
    }

    // RemoveMutatorOnUpgrade.OnUpgraded (10b2260) only checks the
    // purchased path. Other active grants and cooldowns survive.
    pub fn stopTurbo(self: *State, id: i64) void {
        for (self.grants.items, 0..) |g, i| {
            if (g.target != id or g.kind() != .turbo) continue;
            _ = self.grants.orderedRemove(i);
            for (self.slots.items) |*s| if (s.owner == id and s.effect(.turbo) != null) {
                s.timer.until = 0;
            };
            break;
        }
    }

    pub fn remove(self: *State, id: i64) void {
        if (self.overclock) |z| if (z.target == id or z.owner == id) {
            self.overclock = null;
        };
        var i = self.slots.items.len;
        while (i > 0) {
            i -= 1;
            if (self.slots.items[i].owner == id) _ = self.slots.orderedRemove(i);
        }
        i = self.children.items.len;
        while (i > 0) {
            i -= 1;
            if (self.children.items[i].owner == id) _ = self.children.orderedRemove(i);
        }
        i = self.grants.items.len;
        while (i > 0) {
            i -= 1;
            if (self.grants.items[i].target == id) _ = self.grants.orderedRemove(i);
        }
    }

    pub fn refresh(self: *State, m: *const Match) void {
        for (self.slots.items) |*slot| {
            const t = m.tower(slot.owner) orelse continue;
            slot.timer.bonus = slot.spec.scale + t.cooldown + @import("../../powers/techbot.zig").bonus(m, t.id);
            if (t.obyn) |buff| if (std.mem.indexOf(u8, slot.spec.key, "WallOfTrees") != null) {
                slot.timer.bonus += 1 - buff.cooldown;
            };
            slot.timer.enabled = slot.spec.enabled and !t.passenger;
            if (slot.spec.pet) |path| {
                const cfg = m.profile(t);
                const pet = t.handler.?.pets[path].?;
                if (pet.parent != null) slot.timer.enabled = false;
                for (cfg.handler.?.pets, 0..) |*spec, i| {
                    if (spec.path != path) continue;
                    const base = m.data().setup.attacks[cfg.weapons[i].attack].rate;
                    const rate = base - spec.rate * pet.fraction(spec);
                    if (rate > 0) slot.timer.bonus += base / rate - 1;
                }
            }
        }
    }

    pub fn shifting(self: *const State, id: i64) bool {
        for (self.slots.items) |s| if (s.owner == id and s.shift != null) return true;
        return false;
    }

    // DelayedShutoff.Process (1047900) explicitly includes child towers.
    // A parent's own pause during a summon leaves its replacement active.
    pub fn shutoff(self: *const State, id: i64) u32 {
        var until: u32 = 0;
        for (self.grants.items) |g| if (g.target == id and g.shutoff) {
            until = @max(until, g.until);
        };
        return until;
    }

    pub fn paused(self: *const State, id: i64, early: bool) u32 {
        var until = self.shutoff(id);
        for (self.slots.items) |s| {
            if (s.owner != id) continue;
            if (s.blade != null) return none;
            if (!early and (s.shift != null or s.warcry != null)) return none;
            if (!early or s.pause_abilities) until = @max(until, s.pause);
            if (!early) if (s.run) |run| {
                // ActivateAttack.Process (112a930) unpauses the base
                // attack after the replacement's last weapon turn.
                if (run.attack.replace and !run.attack.once and run.attack.phases.len == 0) until = @max(until, run.end +| 1);
            };
        }
        return until;
    }

    pub fn finish(self: *State) void {
        for (self.slots.items) |*s| s.warcry = null;
        for (self.slots.items) |*s| if (s.run) |run| {
            if (run.attack.roundEnd) {
                s.run = null;
                s.timer.until = 0;
            }
        };
    }

    pub fn harvest(self: *State, m: *Match, w: *World) !void {
        for (w.blades) |entry| if (self.get(entry.id)) |slot| {
            slot.blade = if (entry.active.done) null else entry.active;
        };
        var refresh_needed = false;
        var phase: usize = 0;
        for (self.slots.items, w.timers) |*s, timer| {
            const changed = s.timer.last_used != timer.last_used;
            s.timer = timer;
            if (changed) if (s.effect(.turbo)) |e| {
                try grant.apply(m, m.tower(s.owner).?, null, e);
                refresh_needed = true;
            };
            if (s.run) |r| {
                if (r.attack.phases.len != 0) {
                    const seq = w.sequences[phase];
                    phase += 1;
                    if (seq.phase != seq.count) continue;
                } else if (w.clock < r.end - @as(u32, @intFromBool(r.attack.once))) continue;
                s.run = null;
                m.dirty = true;
            }
        }
        if (refresh_needed) m.refresh();
    }

    // Grant expiry is checked before a simulation frame. Darkshift uses
    // absolute ticks and can complete while active round time is stopped.
    pub fn before(self: *State, m: *Match, tick: u32, clock: u32) !void {
        @import("../subtower.zig").before(m, clock);
        var needs_refresh = self.pending_zone;
        self.pending_zone = false;
        if (self.overclock) |z| if (z.until <= clock) {
            self.overclock = null;
            needs_refresh = true;
        };
        for (m.towers.items) |*t| {
            if (t.magazine) |mag| if (mag.until <= clock) {
                t.magazine = null;
                needs_refresh = true;
            };
            if (t.transform_at != 0 and t.transform_at <= tick) try @import("../heroes/hero.zig").transform(m, t);
            if (t.resume_at != 0 and t.resume_at <= tick) {
                t.resume_at = 0;
                t.lifted = false;
                needs_refresh = true;
            }
        }
        for (m.towers.items) |*t| if (t.totem_end != 0 and t.totem_end <= clock) {
            t.totem_end = 0;
            t.totem = null;
            needs_refresh = true;
        };
        var i = self.grants.items.len;
        while (i > 0) {
            i -= 1;
            if (self.grants.items[i].until <= clock) {
                // DelayedShutoff.Process (1047900) starts a distinct
                // no-fire interval when the temporary damage buff ends.
                const g = &self.grants.items[i];
                if (g.kind() == .frostbite) @import("../frost.zig").resetFragments(m, m.clock);
                if (g.kind() == .overcharge and g.count > g.effect.overcharge.decay) {
                    g.count -= g.effect.overcharge.decay;
                    g.until +|= g.effect.overcharge.step;
                } else if (g.kind() == .biohack and !g.shutoff and g.effect.biohack.shutoff != 0) {
                    g.shutoff = true;
                    g.until +|= g.effect.biohack.shutoff;
                } else _ = self.grants.orderedRemove(i);
                needs_refresh = true;
            }
        }
        for (self.slots.items) |*s| {
            if (s.swarm) |*q| if (q.expires <= clock and q.recall(m, s.owner)) {
                s.swarm = null;
                m.dirty = true;
            };
            if (s.warcry) |*pass| if (pass.due <= tick) {
                const effect = s.effect(.warcry);
                if (effect == null or !try pass.advance(m, s.owner, effect.?.warcry, tick)) {
                    s.warcry = null;
                    m.dirty = true;
                }
            };
            if (s.wave.pending() and s.wave.due <= tick) try s.wave.advance(m, s, tick);
            if (s.incoming) |p| if (p.due <= tick) {
                try p.land(m, s.owner);
                s.incoming = null;
            };
            if (s.mine) |mine| if (mine.due <= tick) {
                try mine.emit(m, s.owner);
                s.mine = null;
            };
            if (s.naval_due) |due| if (due <= tick) {
                s.naval_due = null;
                const source = m.tower(s.owner) orelse continue;
                for (s.spec.effects) |*e| if (e.* == .zone and e.zone.water) {
                    try grant.apply(m, source, null, e);
                };
                needs_refresh = true;
            };
            if (s.supply_due) |due| if (due <= tick) {
                s.supply_due = null;
                if (s.effect(.ammo)) |e| {
                    @import("../../economy/resupply.zig").grant(&e.ammo, m, s.owner);
                    needs_refresh = true;
                }
            };
            const shift = s.shift orelse continue;
            if (shift.due > tick) continue;
            s.shift = null;
            m.dirty = true;
            const t = m.tower(s.owner) orelse continue;
            const terrain = m.location(t.shop, shift.point, t.id) orelse continue;
            t.pos = shift.point;
            t.terrain = terrain;
            if (shift.attack != none) {
                m.refresh();
                const impact = @import("../mines.zig").Pending{ .due = tick, .attack = shift.attack, .pos = t.pos, .height = terrain.height };
                try impact.emit(m, s.owner);
            } else needs_refresh = true;
        }
        if (needs_refresh) m.refresh();
    }

    // ActivateAbilityAfterInterval.Initialise/Process (1007640, 10076f0).
    // CanUse gates the interval. IsReady gates the cast itself. The first
    // automatic attempt is due immediately and never spends a manual charge.
    // ActivateAttack.AddProcess (1129860) resumes the attached weapons
    // in their original order, before the next tower processes.
    pub fn periodicTracks(self: *State, m: *Match) void {
        const clock = m.clock +| 1;
        for (self.slots.items) |*s| {
            const attack = s.trackInterval() orelse continue;
            if (s.next_interval > clock or !s.canUse(m)) continue;
            s.next_interval = clock +| s.spec.interval +| 1;
            if (!s.isReady(m, true)) continue;
            s.consume(m, true);
            s.timer.last_used = @intCast(m.tick + 1);
            s.launchAt(m, attack, m.tick + 1, clock);
            m.dirty = true;
        }
    }

    pub fn periodic(self: *State, m: *Match) !void {
        for (self.slots.items) |*s| {
            if (s.spec.interval == 0 or s.next_interval > m.clock or s.trackInterval() != null or !s.canUse(m)) continue;
            s.next_interval = m.clock +| s.spec.interval +| 1;
            if (!s.isReady(m, true) or s.needsTower() or s.effect(.shift) != null) continue;
            const t = m.tower(s.owner) orelse continue;
            try @import("activate.zig").apply(m, t, s, null, t.pos, .{}, true);
        }
    }

    pub fn absoluteLimit(self: *const State, m: *const Match, end: u32) u32 {
        var stop = end;
        for (m.towers.items) |*t| {
            if (t.resume_at != 0) stop = @min(stop, t.resume_at - 1);
            if (t.transform_at != 0) stop = @min(stop, t.transform_at - 1);
        }
        for (self.slots.items) |s| {
            if (s.wave.pending()) stop = @min(stop, s.wave.due - 1);
            if (s.incoming) |p| stop = @min(stop, p.due -| 1);
            if (s.mine) |q| stop = @min(stop, q.due - 1);
            if (s.warcry) |q| stop = @min(stop, q.due -| 1);
            if (s.shift) |q| stop = @min(stop, q.due - 1);
            if (s.naval_due) |due| stop = @min(stop, due - 1);
            if (s.supply_due) |due| stop = @min(stop, due - 1);
        }
        return stop;
    }

    pub fn limit(self: *const State, m: *const Match, end: u32) u32 {
        var stop = self.absoluteLimit(m, @import("../subtower.zig").limit(m, end));
        if (self.overclock) |z| stop = @min(stop, m.tick +| (z.until -| m.clock -| 1));
        for (m.towers.items) |t| if (t.totem_end > m.clock) {
            stop = @min(stop, m.tick +| (t.totem_end - m.clock - 1));
        };
        for (m.towers.items) |*t| if (t.magazine) |mag| {
            if (mag.until != none) stop = @min(stop, m.tick +| (mag.until -| m.clock -| 1));
        };
        for (self.grants.items) |g| if (g.until != none) {
            stop = @min(stop, m.tick +| (g.until -| m.clock - 1));
        };
        for (self.slots.items) |s| {
            if (s.swarm) |q| stop = @min(stop, m.tick +| @max(1, q.expires -| m.clock -| 1));
            if (s.spec.interval != 0) {
                const before_tick = @intFromBool(s.trackInterval() != null);
                stop = @min(stop, m.tick +| @max(1, s.next_interval -| m.clock -| before_tick));
            }
        }
        return stop;
    }
};

pub fn primary(weapons: []const model.Weapon, id: i64) ?u32 {
    for (weapons, 0..) |w, i| if (w.owner == id and w.slot == 0 and w.controller) return @intCast(i);
    return null;
}

pub fn bounty(m: *const Match, t: *const Tower, q: powers.Bounty, a: Allocator) !ability.Bounty {
    var members: std.ArrayList(ability.Bounty.Member) = .empty;
    for (m.towers.items) |*other| if (grant.included(q.towers, other)) {
        try members.append(a, .{ .pos = other.pos, .amount = q.tiers[@min(other.tier(), q.tiers.len - 1)] });
    };
    return .{ .base = q.base, .cap = q.cap, .radius = t.range + q.range, .members = members.items, .bad = q.bad, .boss = q.boss, .tree = if (q.trees) q.tiers[0] else 0 };
}

// Passive triggers can run inside the leak and round-end passes, without
// returning to the match layer unless they actually change the weapon list.
pub fn timers(m: *Match, a: Allocator, data: *model.Inputs, weapons: []model.Weapon) !void {
    const slots = m.abilities.slots.items;
    const values = try a.alloc(ability.Timer, slots.len);
    var passives: std.ArrayList(ability.Passive) = .empty;
    for (weapons[0..data.early]) |*weapon| {
        if (primary(weapons, weapon.owner)) |index| {
            const main = weapons[index];
            if (weapon.control == none or weapon.activation.?.main_rotation) weapon.control = main.control;
            weapon.scrapper = main.scrapper;
        }
        if (weapon.activation.?.main_rotation and weapon.control == none) return error.MissingAbilityControl;
    }
    for (slots, values, 0..) |*s, *timer, i| {
        timer.* = s.timer;
        timer.scrapper = none;
        const spec = s.spec;
        const t = m.tower(s.owner) orelse return error.MissingAbilityOwner;
        const index = primary(weapons, s.owner) orelse continue;
        timer.scrapper = weapons[index].scrapper;
        if ((spec.passive.len == 0 and s.effect(.relief) == null) or !spec.supported() or t.morph != null) continue;
        // Ability.OnRoundEndSim calls Activate, which consults every
        // behavior before spending a use or applying even the life bonus.
        if (s.effect(.bounty)) |effect_spec| if (!effect_spec.bounty.canUse()) continue;
        var p = ability.Passive{
            .slot = index,
            .timer = @intCast(i),
            .events = spec.passive,
            .pulses = &.{},
            .duration = 0,
            .immunity = &.{},
            .turbo = false,
            .shared = 0,
            .delayed_until = if (m.abilities.shifting(s.owner) or t.lifted or @import("../../maps/maps.zig").blocked(m, t)) none else if (t.paragon) |p| m.clock +| (p.ready -| m.tick) else 0,
            .round_limit = @intCast(@max(0, spec.roundLimit)),
            .game_limit = @intCast(@max(0, spec.gameLimit)),
            .cost = spec.cost,
            .restricted = spec.restricted,
        };
        if (spec.shared) {
            for (slots[0 .. i + 1], 0..) |*peer, j| if (peer.spec.shared and same(spec.name, peer.spec.name)) {
                p.shared = @intCast(j + 1);
                break;
            };
        }
        var pulses: std.ArrayList(ability.Pulse) = .empty;
        for (spec.effects) |e| switch (e) {
            .barrier => |q| p.barrier = q,
            .warcry, .shift => {},
            .relief => |q| p.relief = q,
            .damageAll => |q| try pulses.append(a, q),
            .immunity => |q| {
                p.duration = q.duration;
                p.immunity = q.allowed;
            },
            .lives => |q| p.lives += q.amount,
            .turbo => |q| {
                p.turbo = true;
                if (q.block) p.duration = q.duration;
            },
            .bounty => |q| p.bounty = try bounty(m, t, q, a),
            else => if (spec.passive.len != 0) return error.UnsupportedPassive,
        };
        p.pulses = pulses.items;
        try passives.append(a, p);
    }
    data.timers = values;
    data.passives = passives.items;
}
