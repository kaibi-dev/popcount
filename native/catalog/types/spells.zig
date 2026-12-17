const model = @import("../model.zig");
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
    pub fn prevents(active: Kind, next: Kind) bool {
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

    pub fn valid(s: *const Spell, n: usize) bool {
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
    motion: @import("heroes.zig").Spirit.Motion,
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
    pub fn rate(self: *const Book, mana: u32) u32 {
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
