//! One manager per solo player. Keep only stable catalog references and
//! copied values here so a fork or rebind never retains another arena.
const std = @import("std");
const model = @import("../../catalog/model.zig");
const World = @import("../../sim/world.zig").World;
const Match = @import("../../sim/match.zig").Match;
const Vec = @import("../../core/track.zig").Vec;
const Spirit = @import("spirit.zig").State;
const magic = @import("spells.zig");
const Kind = magic.Kind;
const projectiles = @import("../../combat/projectile.zig");
const Shot = projectiles.Shot;
const Bloon = @import("../../bloons/bloon.zig").Bloon;

pub const Haunt = struct { mana: u32, bonus: u32, attack: u32 };
pub const Follower = struct { spirit: u1, spell: ?Kind = null };
const Observation = struct {
    mana: u32,
    spirit: Vec,
    echo: ?Vec,
    spells: []const Spell,
    const Spell = struct { name: Kind, index: u32, cost: u32, active: bool, usable: bool, cooldown: u32, remaining: ?u32 };
};

fn permitsCash(m: *const Match) bool {
    const mode = m.data().mode;
    return !std.mem.eql(u8, mode, "Clicks") and !std.mem.eql(u8, mode, "Deflation");
}

pub fn cast(m: *Match, index: u32) !void {
    const kind = std.enums.fromInt(Kind, index) orelse return error.UnknownSpell;
    const manager = if (m.corvus) |*c| c else return error.NoSpellbook;
    const s = manager.book.lookup(kind) orelse return error.SpellLocked;
    if (!manager.allowed(m, s)) return error.SpellUnavailable;
    try m.ensureBound();
    const w = &m.world.?;
    const c = &w.corvus.?;
    if (c.spells.active(kind)) {
        c.spells.end(s);
    } else {
        c.spells.begin(c.book, s);
        switch (kind) {
            .Echo => c.spirits[1] = c.spirits[0],
            .Nourishment => {
                const value = model.roundEven(@as(f32, @floatFromInt(c.spells.mana)) * s.cashPerMana / 5) * 5;
                c.spells.mana = 0;
                w.cycles[c.slot].earned += value;
                w.economy.receive(w, value * w.data.economy.multiplier);
            },
            .Trample => {
                c.spirits[0].trample(w, true);
                if (c.spells.active(.Echo)) c.spirits[1].trample(w, false);
            },
            .Overload => {
                for (c.spirits[0..c.count()]) |*sp| try c.emit(w, s.attack, sp.pos, 0, null, null);
            },
            else => {},
        }
        try w.flush();
    }
    try m.harvest(w);
}

pub const Manager = struct {
    id: i64,
    slot: u32 = 0,
    book: *const magic.Book,
    mode: model.Target = .First,
    reach: f32 = 0,
    camo: bool = false,
    spirits: [2]Spirit,
    spells: magic.State = .{},
    haunted_mana: ?u32 = null,
    parent_ready: [2]u32 = @splat(0),

    pub fn init(book: *const magic.Book, id: i64, pos: Vec, tick: u32) Manager {
        return .{ .id = id, .book = book, .spirits = @splat(Spirit.start(pos, tick, book.motion)) };
    }

    fn count(self: *const Manager) usize {
        return if (self.spells.active(.Echo)) 2 else 1;
    }

    pub fn sight(self: *const Manager) bool {
        return self.camo or self.spells.active(.Vision);
    }

    pub fn allowed(self: *const Manager, m: *const Match, s: *const magic.Spell) bool {
        const t = m.tower(self.id) orelse return false;
        if (t.lifted or m.abilities.shifting(t.id) or m.abilities.shutoff(t.id) > m.clock) return false;
        return self.spells.allowed(s, m.active and m.phase == .playing, permitsCash(m));
    }

    pub fn observe(self: *const Manager, m: *const Match, a: std.mem.Allocator) !Observation {
        const list = try a.alloc(Observation.Spell, self.book.spells.len);
        for (self.book.spells, list) |*s, *info| {
            const t = self.spells.timers[s.index];
            info.* = .{
                .name = s.name,
                .index = s.index,
                .cost = s.cost,
                .active = t.left != 0,
                .usable = self.allowed(m, s),
                .cooldown = t.cooldown,
                .remaining = if (t.left == model.none) null else t.left,
            };
        }
        return .{ .mana = self.spells.mana, .spirit = self.spirits[0].pos, .echo = if (self.count() == 2) self.spirits[1].pos else null, .spells = list };
    }

    pub fn add(self: *Manager, amount: u32) void {
        self.spells.gain(self.book, amount);
    }

    // SyphonManaFromGraveyards.Activate (1192b00) drains the oldest
    // bucket first, including one RBE from nonempty fractional quotas.
    pub fn syphon(self: *Manager, w: *World, reach: f32, percent: f32) void {
        if (percent == 0) return;
        const pos = w.data.weapons[self.slot].pos;
        for (w.data.graves) |*g| {
            if (g.pos.sub(pos).len2() > reach * reach) continue;
            const pool = g.total();
            if (pool == 0) continue;
            const n = @min(pool, @max(1, @as(u32, @intFromFloat(@as(f32, @floatFromInt(pool)) * percent))));
            g.deduct(n);
            self.add(n);
        }
    }

    pub fn attach(self: *Manager, layer: model.Layer, haunt: Haunt) void {
        if (self.haunted_mana == null) self.haunted_mana = layer.number *| haunt.mana;
    }

    fn haunted(w: *const World) bool {
        for (w.bloons.items) |b| {
            if (b.hp == 0) continue;
            for (b.effects) |e| if (w.data.effects[e.spec].haunt != null) return true;
        }
        return false;
    }

    // OnBloonDegrade (12d9520) waits for the last attached behavior.
    // A leak removes the effect without awarding mana (12d9750).
    pub fn popped(self: *Manager, w: *World, haunt: Haunt, pos: Vec) !void {
        const amount = self.haunted_mana orelse return;
        if (haunted(w)) return;
        self.haunted_mana = null;
        self.add(amount);
        const burst = projectiles.Emission{
            .weapon = self.slot,
            .attack = haunt.attack,
            .pos = pos,
            .height = w.data.terrain.elevation(pos),
        };
        try burst.release(w);
    }

    fn emit(self: *Manager, w: *World, attack: u32, pos: Vec, angle: f32, target: ?usize, link: ?Follower) !void {
        const a = w.attack(attack);
        const first = w.created.items.len;
        const shot = projectiles.Emission{
            .weapon = self.slot,
            .attack = attack,
            .pos = pos,
            .height = w.data.terrain.elevation(pos),
            .direction = angle,
        };
        try shot.release(w);
        if (a.instant) {
            var hit = w.created.pop().?;
            const index = target orelse return error.MissingInstantTarget;
            hit.pos = w.bloons.items[index].pos;
            hit.target = w.bloons.items[index].id;
            try @import("../../combat/damage.zig").strike(w, &hit, index);
            return;
        }
        for (w.created.items[first..]) |*p| {
            p.motion.spirit = link;
            if (target) |index| p.target = w.bloons.items[index].id;
            p.inherit_camo = self.sight();
        }
    }

    fn follow(self: *Manager, w: *World, sp: u1, kind: ?Kind) !void {
        const attack = if (kind) |k| self.book.lookup(k).?.attack else self.book.main;
        for (w.shots.items) |*p| {
            if (p.attack != attack or p.ttl == 0) continue;
            const link = p.motion.spirit orelse continue;
            if (link.spirit == sp and link.spell == kind) return;
        }
        try self.emit(w, attack, self.spirits[sp].pos, 0, null, .{ .spirit = sp, .spell = kind });
    }

    pub fn hauntTarget(self: *Manager, w: *World, source: model.Weapon, a: *const model.Attack) ?@import("../../bloons/bloon.zig").Aim {
        var query = a.*;
        query.camo = self.sight();
        return @import("../../bloons/bloon.zig").select(w, source, &query, null, null);
    }

    fn absorbed(self: *const Manager) bool {
        for ([_]Kind{ .Recovery, .AncestralMight, .Malevolence }) |kind| {
            if (!self.spells.active(kind)) continue;
            if (self.spells.timers[kind.index()].elapsed >= self.book.lookup(kind).?.absorb) return true;
        }
        return false;
    }

    fn weapon(self: *Manager, w: *World, k: Kind, point: Vec, ready: *u32, angle: f32) !void {
        if (!self.spells.active(k) or w.clock < ready.*) return;
        const s = self.book.lookup(k).?;
        var aim = angle;
        var victim: ?usize = null;
        if (k == .Ember) {
            for (w.data.terrain.areas) |ar| {
                if (ar.track and ar.inside(point)) break;
            } else return;
        }
        if (k == .AncestralMight or k == .Spear) {
            var source = w.data.weapons[self.slot];
            source.pos = point;
            source.mode = .Strong;
            var a = w.attack(s.attack).*;
            a.reach = s.range;
            a.camo = self.sight();
            a.through = true;
            const target = @import("../../bloons/bloon.zig").select(w, source, &a, null, null) orelse return;
            victim = w.indexOf(target.id) orelse return;
            aim = w.bloons.items[victim.?].pos.sub(point).rotation();
        }
        try self.emit(w, s.attack, point, aim, victim, null);
        ready.* = w.clock +| s.period;
    }

    pub fn advance(self: *Manager, w: *World) !void {
        if (self.haunted_mana != null and !haunted(w)) self.haunted_mana = null;
        self.spells.advance(self.book);
        const parent = w.data.weapons[self.slot];
        if (parent.muted_until > w.clock) return;
        try self.weapon(w, .AncestralMight, parent.pos, &self.parent_ready[0], 0);
        try self.weapon(w, .Malevolence, parent.pos, &self.parent_ready[1], 0);
        if (self.absorbed() or self.spells.active(.Overload)) return;
        var speed: f32 = 1 + magic.fraction(self.spells.mana) * (self.book.attune[0] - 1);
        var turn: f32 = 1;
        if (self.spells.active(.Haste)) {
            const s = self.book.lookup(.Haste).?;
            speed *= s.orbitSpeedMultiplier;
            turn = s.turnSpeedMultiplier;
        }
        for (self.spirits[0..self.count()], 0..) |*sp, i| {
            const index: u1 = @intCast(i);
            if (self.spells.active(.Trample) and sp.state == .track) {
                const s = self.book.lookup(.Trample).?;
                const rate = (self.book.motion.maxSpeedPerFrame + s.speedBonusFrames) * speed;
                _ = sp.along(w, rate, i == 0);
            } else {
                sp.move(w, self.slot, self.book.motion, speed, turn, self.sight(), i == 1);
            }
            try self.follow(w, index, null);
            for ([_]Kind{ .Repel, .Trample, .Frostbound }) |k| if (self.spells.active(k)) try self.follow(w, index, k);
            if (self.spells.active(.Storm)) sp.spin += self.book.lookup(.Storm).?.turn;
            try self.weapon(w, .Storm, sp.pos, &sp.ready[0], sp.spin);
            try self.weapon(w, .Spear, sp.pos, &sp.ready[1], 0);
            try self.weapon(w, .Ember, sp.pos, &sp.ready[2], 0);
        }
        if (self.spells.active(.Trample)) {
            for (self.spirits[0..self.count()]) |sp| {
                if (sp.state == .track) break;
            } else self.spells.end(self.book.lookup(.Trample).?);
        }
        try w.flush();
    }
};

// SyncProjectileMovementToTower and HasSpellcastProjectile identify an
// attached projectile even after a tower list rebuild or checkpoint fork.
pub fn sync(w: *World, p: *Shot, link: Follower) bool {
    const self = if (w.corvus) |*q| q else return false;
    if (link.spirit >= self.count() or w.data.weapons[p.weapon].owner != self.id) return false;
    const a = w.attack(p.attack);
    if (link.spell) |k| {
        if (!self.spells.active(k) or p.attack != self.book.lookup(k).?.attack) return false;
    } else {
        if (p.attack != self.book.main) return false;
        const scale = (self.book.attune[1] - 1) * @as(f32, @floatFromInt(a.damage)) * magic.fraction(self.spells.mana);
        p.motion.bonus_damage = @intFromFloat(@max(0, model.roundEven(scale)));
        p.radius = a.radius;
        if (self.spells.active(.Aggression)) {
            const s = self.book.lookup(.Aggression).?;
            p.radius *= s.sizeMultiplier;
            const gap: u32 = @intFromFloat(@max(1, @as(f32, @floatFromInt(a.clear)) * s.rehitCooldownMultiplier));
            if (p.elapsed != 0 and p.elapsed % gap == 0) p.hits.clearRetainingCapacity();
        }
    }
    p.pos = self.spirits[link.spirit].pos;
    p.inherit_camo = self.sight();
    return true;
}

pub fn paused(w: *const World, p: *const Shot) bool {
    const c = if (w.corvus) |*q| q else return true;
    return c.absorbed() or c.spells.active(.Overload) or w.data.weapons[p.weapon].muted_until > w.clock;
}
