//! Per-player CorvusManager state. All clocks are in active round frames.
//! Stable numeric keys are the game's CorvusSpellType values.
const std = @import("std");
const specs = @import("../../catalog/types/spells.zig");
const model = @import("../../catalog/model.zig");
const none = model.none;
pub const count = specs.count;
pub const Kind = specs.Kind;
pub const Spell = specs.Spell;
pub const Book = specs.Book;
pub const fraction = specs.fraction;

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

    pub fn advance(self: *State, book: *const Book, emitting: bool) void {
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
        // SpiritualWill.Process (1301710) calls IsCurrentSpawnRoundEmitting
        // (12b39a0), so empty tails of rounds earn no passive mana.
        if (emitting) self.gained += 1;
        if (self.gained == 60) {
            self.gain(book, book.regen);
            self.gained = 0;
        }
    }
};

test "Spiritual Will carries partial seconds but pauses after the last spawn" {
    const book = Book{ .motion = undefined, .main = 0, .regen = 4, .spells = &.{} };
    var state = State{ .gained = 59 };
    for (0..120) |_| state.advance(&book, false);
    try std.testing.expectEqual(0, state.mana);
    try std.testing.expectEqual(59, state.gained);
    state.advance(&book, true);
    try std.testing.expectEqual(4, state.mana);
    try std.testing.expectEqual(0, state.gained);
}
