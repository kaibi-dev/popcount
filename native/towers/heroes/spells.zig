//! Per-player CorvusManager state. All clocks are in active round frames.
//! Stable numeric keys are the game's CorvusSpellType values.
const std = @import("std");
const model = @import("../../catalog/model.zig");
const none = model.none;
pub const count = 16;
pub const Kind = enum(u32) {
    Aggression,
    Malevolence,
    Spear,
    Storm,
    AncestralMight,
    Recovery,
    SoulBarrier,
    Frostbound,
    Ember,
    Overload,
    Repel,
    Haste,
    Echo,
    Trample,
    Nourishment,
    Vision,

    pub fn index(kind: Kind) u32 {
        return @backingInt(kind);
    }

    // CorvusManager..ctor (12de260) keys the list by the active spell,
    // not the spell requested. The restrictions are asymmetric.
    fn prevents(active: Kind, next: Kind) bool {
        return switch (active) {
            .Trample => switch (next) {
                .Malevolence, .AncestralMight, .Recovery, .Echo => true,
                else => false,
            },
            .Malevolence, .AncestralMight => switch (next) {
                .Ember, .Repel, .Frostbound, .Haste, .Echo, .Trample, .Aggression => true,
                .Malevolence => active == .AncestralMight,
                else => false,
            },
            .Overload => switch (next) {
                .Recovery, .SoulBarrier, .Overload, .Nourishment => false,
                else => true,
            },
            else => false,
        };
    }
};

pub const Spell = struct {
    name: Kind,
    index: u32,
    level: u32,
    cost: u32,
    duration: u32 = 0,
    cooldown: u32 = 0,
    drain: u32 = 0,
    interval: u32 = 0,
    attack: u32 = none,
    range: f32 = 0,
    period: u32 = 0,
    turn: f32 = 0,
    absorb: u32 = 0,
    orbitSpeedMultiplier: f32 = 1,
    turnSpeedMultiplier: f32 = 1,
    sizeMultiplier: f32 = 1,
    rehitCooldownMultiplier: f32 = 1,
    manaPerLifeAbsorbed: u32 = 1,
    maxLivesAbsorbed: u32 = 0,
    spellRecoveryRate: f32 = 1,
    cashPerMana: f32 = 0,
    speedBonusFrames: f32 = 0,

    fn valid(s: *const Spell, n: usize) bool {
        if (s.index != s.name.index() or s.level > 20 or s.cost > 800 or
            s.drain > 0 and s.interval == 0 or s.manaPerLifeAbsorbed == 0 or
            s.manaPerLifeAbsorbed > 800 or s.spellRecoveryRate < 1 or s.spellRecoveryRate > 60 or
            s.cashPerMana < 0 or s.cashPerMana > 1e6 or s.rehitCooldownMultiplier <= 0) return false;
        switch (s.name) {
            .Storm, .Spear, .Malevolence, .AncestralMight, .Ember => return s.attack < n and s.period > 0,
            .Trample, .Overload, .Repel, .Frostbound => return s.attack < n,
            else => return s.attack == none,
        }
    }
};

pub const Book = struct {
    motion: @import("spirit.zig").Motion,
    main: u32,
    regen: u32,
    attune: [2]f32 = .{ 1, 1 },
    balance: [4]f32 = .{ 0, 1, 1, 1 },
    spells: []const Spell,

    pub fn valid(self: *const Book, n: usize) bool {
        if (self.main >= n or self.regen > 800 or self.spells.len > count or self.balance[0] >= self.balance[1] or
            self.balance[2] > 10 or self.balance[3] < 0 or self.balance[2] < self.balance[3] or
            self.attune[0] < 0 or self.attune[0] > 10 or self.attune[1] < 0 or self.attune[1] > 10 or !self.motion.valid()) return false;
        var seen: [count]bool = @splat(false);
        for (self.spells) |*s| {
            if (!s.valid(n) or seen[s.index]) return false;
            seen[s.index] = true;
        }
        return true;
    }

    pub fn lookup(self: *const Book, kind: Kind) ?*const Spell {
        for (self.spells) |*s| if (s.name == kind) return s;
        return null;
    }

    // Balance.ManaGenerationEquation (12ee560) is linear between the
    // thresholds. AddMana (12d2540) truncates the rate before multiplying.
    fn rate(self: *const Book, mana: u32) u32 {
        const b = self.balance;
        const x = fraction(mana);
        if (x <= b[0]) return @intFromFloat(b[2]);
        if (x >= b[1]) return @intFromFloat(b[3]);
        const slope = (b[3] - b[2]) / (b[1] - b[0]);
        return @intFromFloat((b[3] - slope * b[1]) + x * slope);
    }
};

pub fn fraction(mana: u32) f32 {
    return @as(f32, @floatFromInt(mana)) / 800;
}

pub const Timer = struct {
    left: u32 = 0,
    cooldown: u32 = 0,
    due: u32 = 0,
    elapsed: u32 = 0,
};

pub const State = struct {
    mana: u32 = 0,
    gained: u32 = 0,
    absorbed: u32 = 0,
    timers: [count]Timer = @splat(.{}),
    order: [count]Kind = @splat(.Aggression),
    draining: u32 = 0,

    pub fn active(self: *const State, k: Kind) bool {
        return self.timers[k.index()].left != 0;
    }

    pub fn gain(self: *State, book: *const Book, n: u32) void {
        self.mana = @min(800, self.mana +| n *| book.rate(self.mana));
    }

    pub fn allowed(self: *const State, s: *const Spell, running: bool, cash: bool) bool {
        if (self.active(s.name)) return s.drain != 0;
        if (!running or s.cost > self.mana or self.timers[s.index].cooldown > 0) return false;
        if (s.name == .Nourishment and (!cash or self.mana == 0)) return false;
        if (s.name == .Echo and self.active(.Recovery)) return false;
        for ([_]Kind{ .Trample, .Malevolence, .AncestralMight, .Overload }) |k|
            if (self.active(k) and k.prevents(s.name)) return false;
        return true;
    }

    pub fn end(self: *State, s: *const Spell) void {
        if (s.drain != 0) for (self.order[0..self.draining], 0..) |kind, i| {
            if (kind != s.name) continue;
            self.draining -= 1;
            std.mem.copyForwards(Kind, self.order[i..self.draining], self.order[i + 1 .. self.draining + 1]);
            break;
        };
        self.timers[s.index] = .{ .cooldown = s.cooldown };
    }

    pub fn cancel(self: *State, book: *const Book, k: Kind) void {
        if (self.active(k)) self.end(book.lookup(k).?);
    }

    fn clear(self: *State, book: *const Book, recovery: bool) void {
        for (book.spells) |*s| {
            if (s.name == .Overload or recovery and s.name == .Recovery) continue;
            if (self.active(s.name)) self.end(s);
        }
    }

    pub fn begin(self: *State, book: *const Book, s: *const Spell) void {
        // EnterRecoveryState (12d6680), Malevolence.ToggleOn (12fccf0)
        // and AncestralMight.Cast (12ed660) cancel in-flight spells.
        switch (s.name) {
            .Recovery => self.clear(book, true),
            .AncestralMight, .Malevolence => {
                self.cancel(book, .Aggression);
                self.cancel(book, .Echo);
                if (s.name == .AncestralMight) self.cancel(book, .Malevolence);
            },
            else => {},
        }
        self.mana -= s.cost;
        const toggle = s.drain != 0;
        if (toggle) {
            self.order[self.draining] = s.name;
            self.draining += 1;
        }
        const indefinite = toggle or s.name == .Trample;
        self.timers[s.index] = .{
            .left = if (indefinite) none else s.duration,
            .cooldown = if (indefinite or s.duration > 0) 0 else s.cooldown,
            .due = s.interval,
        };
        if (s.name == .SoulBarrier) self.absorbed = 0;
    }

    pub fn absorb(self: *State, book: *const Book, loss: f64) f64 {
        if (!self.active(.SoulBarrier)) return loss;
        const s = book.lookup(.SoulBarrier).?;
        const budget = @min(self.mana, s.maxLivesAbsorbed -| self.absorbed);
        const shield: f64 = @floatFromInt(budget / s.manaPerLifeAbsorbed);
        const take = @min(loss, shield);
        const spent = @as(u32, @intFromFloat(take * @as(f64, @floatFromInt(s.manaPerLifeAbsorbed))));
        self.absorbed += spent;
        self.mana -= spent;
        if (self.absorbed >= s.maxLivesAbsorbed or self.mana == 0) self.end(s);
        return loss - take;
    }

    pub fn advance(self: *State, book: *const Book) void {
        // Ongoing spells share one pool. Failure to pay a drain toggles
        // all active continuous spells off (12d41c0).
        for (self.order[0..self.draining]) |k| {
            const t = &self.timers[k.index()];
            t.due -= 1;
            if (t.due != 0) continue;
            const s = book.lookup(k).?;
            if (s.drain > self.mana) {
                while (self.draining > 0) self.end(book.lookup(self.order[self.draining - 1]).?);
                break;
            }
            self.mana -= s.drain;
            t.due = s.interval;
        }
        // Overload.Cast (12fe6f0) queues cancellation ten frames later.
        if (self.active(.Overload) and self.timers[Kind.Overload.index()].elapsed == 9)
            self.clear(book, false);
        const recovery = self.active(.Recovery);
        const step: u32 = if (recovery) @intFromFloat(book.lookup(.Recovery).?.spellRecoveryRate) else 1;
        var cooling = false;
        for (book.spells) |*s| {
            const t = &self.timers[s.index];
            if (t.left != 0) {
                t.elapsed +|= 1;
                if (t.left != none) t.left -= 1;
                if (t.left == 0) self.end(s);
            }
            t.cooldown -|= if (s.name == .Nourishment) 1 else step;
            if (t.cooldown > 0) cooling = true;
        }
        if (recovery and !cooling and self.timers[Kind.Recovery.index()].elapsed > 60) self.end(book.lookup(.Recovery).?);
        self.gained += 1;
        if (self.gained == 60) {
            self.gain(book, book.regen);
            self.gained = 0;
        }
    }
};
