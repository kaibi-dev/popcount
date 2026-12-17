//! Finite, explicitly granted solo powers. Catalogs own immutable specs.
//! Matches own the remaining charges and activation timers.
const std = @import("std");

pub const Kind = enum(u32) {
    SuperMonkeyStorm,
    MonkeyBoost,
    Thrive,
    DartTime,
    CashDrop,
    BananaFarmer,
    Pontoon,
    RoadSpikes,
    GlueTrap,
    MoabMine,
    CamoTrap,
    PortableLake,
    TechBot,
    EnergisingTotem,
    BananaFarmerPro,
    SuperMonkeyBeacon,
    MonkeyBoostPro,
    TechBotPrime,
    PortableLakePro,

    pub fn allowed(k: Kind, mode: []const u8) bool {
        if (std.mem.eql(u8, mode, "Clicks") or std.mem.eql(u8, mode, "CHIMPS")) return false;
        // DeflationModel.Mutate (1480860) disables these standard powers.
        if (std.mem.eql(u8, mode, "Deflation")) return k != .CashDrop and k != .BananaFarmer and k != .BananaFarmerPro and k != .Thrive;
        return true;
    }
    pub fn track(k: Kind) bool {
        return switch (k) {
            .RoadSpikes, .GlueTrap, .MoabMine, .CamoTrap => true,
            else => false,
        };
    }
    pub fn tower(k: Kind) bool {
        return switch (k) {
            .BananaFarmer, .Pontoon, .PortableLake, .TechBot, .EnergisingTotem, .BananaFarmerPro, .SuperMonkeyBeacon, .MonkeyBoostPro, .TechBotPrime, .PortableLakePro => true,
            else => false,
        };
    }
    pub fn targeted(k: Kind) bool {
        return k.track() or k.tower() or k == .CashDrop;
    }
};

pub const limit = @typeInfo(Kind).@"enum".field_names.len;
pub const Grant = struct { kind: Kind, count: u32 };
pub const Spec = struct {
    kind: Kind,
    count: u32,
    price: u32,
    between: bool,
    shop: ?u32 = null,
    attack: ?u32 = null,
    duration: u32 = 0,
    delay: u32 = 0,
    amount: f32 = 0,
    rate: f32 = 1,
    speed: f32 = 1,
    radius: f32 = 0,
    salvage: f32 = 0,
    ambush: bool = false,

    pub fn validate(s: Spec, d: *const @import("../catalog/catalog.zig").Definition) !void {
        if (s.count == 0 or (s.kind.track() or s.kind == .SuperMonkeyStorm) != (s.attack != null) or s.kind.tower() != (s.shop != null)) return error.InvalidPower;
        if (s.shop) |id| {
            if (id >= d.shop.len or d.shop[id].available or !std.mem.eql(u8, d.shop[id].name, @tagName(s.kind))) return error.InvalidPower;
        }
        if (s.attack) |id| if (id >= d.setup.attacks.len) return error.InvalidPower;
        if (!(s.rate > 0 and s.speed > 0 and s.amount >= 0)) return error.InvalidPower;
        switch (s.kind) {
            .MonkeyBoost, .DartTime, .EnergisingTotem => if (s.duration == 0) return error.InvalidPower,
            .Thrive, .SuperMonkeyStorm => if (s.amount == 0) return error.InvalidPower,
            .CashDrop => if (s.amount == 0 or s.duration <= s.delay or !(s.radius > 0 and s.salvage >= 0)) return error.InvalidPower,
            else => {},
        }
    }
};

pub fn validate(d: *const @import("../catalog/catalog.zig").Definition) !void {
    if (d.powers.len > limit) return error.InvalidPower;
    var seen = std.EnumSet(Kind).init(.{});
    for (d.powers) |s| {
        if (!s.kind.allowed(d.mode)) return error.PowersDisabled;
        if (seen.contains(s.kind)) return error.DuplicatePower;
        seen.insert(s.kind);
        try s.validate(d);
    }
}

const sim = @import("../sim/match.zig");
const model = @import("../catalog/model.zig");
const Vec = @import("../core/track.zig").Vec;
const Match = sim.Match;
const World = @import("../sim/world.zig").World;
const catalog = @import("../catalog/catalog.zig");
const Location = @import("../maps/placement.zig").Location;
pub const owner: i64 = -3;

pub fn find(m: *const Match, kind: Kind) ?*const Spec {
    for (m.data().powers) |*s| if (s.kind == kind) return s;
    return null;
}

// Match-local IDs increase monotonically. Monkey Boost and Thrive affect
// all towers present when activated. Dart Time additionally subscribes to
// tower creation and bloon spawning (1273010, 1272c50).
pub const State = struct {
    stock: [limit]u32 = @splat(0),
    boost_due: u32 = 0,
    boost_rate: f32 = 1,
    boost_before: i64 = 0,
    dart_due: u32 = 0,
    dart_rate: f32 = 1,
    bloon_speed: f32 = 1,
    thrive_rounds: u32 = 0,
    cash_factor: f32 = 1,
    thrive_before: i64 = 0,
    links: u32 = 0,
    radial: bool = false,

    pub fn init(powers: []const Spec) State {
        var result: State = .{};
        for (powers) |s| result.stock[@backingInt(s.kind)] = s.count;
        return result;
    }

    pub fn available(state: State, m: *const Match, s: *const Spec) bool {
        return m.phase == .playing and state.stock[@backingInt(s.kind)] > 0 and
            (m.active or s.between) and (s.kind != .Thrive or state.thrive_rounds == 0);
    }

    pub fn income(state: State, id: i64) f32 {
        return if (id < state.thrive_before) state.cash_factor else 1;
    }

    pub fn effects(state: *const State, t: *const sim.Tower, out: *@import("../towers/variants.zig").Effects) !void {
        if (t.id < state.boost_before) try out.add(.rate, state.boost_rate);
        if (state.dart_due != 0) {
            // DartTimeModel.TowerTimeSlowMutatorClass (145d260).
            try out.add(.rate, 1 / state.dart_rate);
        }
    }

    pub fn start(state: *State) void {
        if (state.thrive_rounds == 0) return;
        state.thrive_rounds -= 1;
        if (state.thrive_rounds == 0) {
            state.cash_factor = 1;
            state.thrive_before = 0;
        }
    }

    pub fn tick(state: *State, m: *Match, end: u32) !u32 {
        var stop = end;
        if (state.boost_due != 0) {
            if (state.boost_due <= m.clock) {
                state.boost_due = 0;
                state.boost_before = 0;
                state.boost_rate = 1;
                m.dirty = true;
            } else stop = @min(stop, m.tick +| (state.boost_due - m.clock));
        }
        if (state.dart_due != 0) {
            if (state.dart_due <= m.clock) {
                state.dart_due = 0;
                state.dart_rate = 1;
                state.bloon_speed = 1;
                m.dirty = true;
            } else stop = @min(stop, m.tick +| (state.dart_due - m.clock));
        }
        if (state.links != 0 or state.radial) return @import("techbot.zig").process(m, stop);
        return stop;
    }
};

pub fn finish(m: *Match) void {
    var changed = false;
    for (m.towers.items) |*t| if (t.totem_rounds) |*rounds| {
        if (rounds.* == 0) continue;
        rounds.* -= 1;
        if (rounds.* == 0) changed = true;
    };
    if (changed) m.refresh();
}

pub fn canUse(m: *const Match, s: *const Spec, pos: Vec) !Location {
    if (!m.powers.available(m, s)) return error.PowerUnavailable;
    if (!s.kind.targeted()) return .{};
    if (!(@abs(pos.x) <= 150 and @abs(pos.y) <= 116)) return error.InvalidPlacement;
    if (s.shop) |shop| {
        if (m.towers.items.len >= catalog.max_towers) return error.UnavailableTower;
        return m.location(shop, pos, -1) orelse error.InvalidPlacement;
    }
    if (s.kind.track()) {
        // TrackPower.CheckLocation (1282e10) tests a five-unit radius.
        var segments = @import("../towers/supply.zig").Segments{ .paths = if (m.world) |*w| w.data.paths else m.data().setup.paths, .caches = m.catalog.caches, .origin = pos, .reach = 5 };
        const spot = segments.next() orelse return error.InvalidPlacement;
        return .{ .height = spot.height };
    }
    return .{ .height = m.data().setup.terrain.elevation(pos) };
}

pub fn use(m: *Match, q: sim.Action) !void {
    const kind = std.enums.fromInt(Kind, q.path) orelse return error.UnknownPower;
    const s = find(m, kind) orelse return error.PowerUnavailable;
    if (q.points != @intFromBool(kind.targeted())) return error.InvalidPointCount;
    const loc = try canUse(m, s, q.pos);
    const state = &m.powers;
    if (s.shop) |shop| {
        try m.placePower(shop, q.pos, loc);
        const placed = &m.towers.items[m.towers.items.len - 1];
        // Tech Bot controls bind through Match.configure on both placement and upgrade.
        if (kind == .EnergisingTotem) placed.totem_rounds = s.duration;
    } else switch (kind) {
        .MonkeyBoost => {
            state.boost_due = m.clock +| s.duration;
            state.boost_rate = s.rate;
            state.boost_before = m.next_id;
            m.dirty = true;
        },
        .DartTime => {
            state.dart_due = m.clock +| s.duration;
            state.dart_rate = s.rate;
            state.bloon_speed = s.speed;
            m.dirty = true;
        },
        .Thrive => {
            // Thrive.Activate and OnRoundStart (12826a0, 1282b00).
            state.thrive_rounds = 2;
            state.cash_factor = s.amount;
            state.thrive_before = m.next_id;
            m.dirty = true;
        },
        else => try release(m, s, q.pos, loc.height),
    }
    state.stock[@backingInt(kind)] -= 1;
}

// Keep one inert source across rebinds. It owns persistent power shots
// and DamageAll passes without awarding their pops to any tower.
pub fn bind(a: std.mem.Allocator, weapons: *std.ArrayList(model.Weapon), powers: []const Spec, income: f32) !void {
    for (powers) |s| if (s.attack) |id| {
        for (weapons.items) |*item| if (item.owner == owner) {
            item.sold = false;
            item.income = income;
            return;
        };
        try weapons.append(a, .{ .owner = owner, .attack = id, .mode = .First, .pos = .{}, .income = income, .ready = 0 });
        return;
    };
}

fn release(m: *Match, s: *const Spec, pos: Vec, height: f32) !void {
    try m.ensureBound();
    const w = &m.world.?;
    if (s.kind == .CashDrop) {
        if (w.economy.pickups.items.len >= model.max_entities) return error.TooManyPickups;
        try w.economy.pickups.append(w.alloc, .{
            .owner = owner,
            .farm = model.none,
            .value = s.amount,
            .drop = .{ .wait = 0, .lives = false, .pickup = .{ .delay = s.delay, .duration = s.duration, .collect = s.radius, .salvage = s.salvage } },
            .start = pos,
            .end = pos,
            .pos = pos,
            .start_z = height,
            .end_z = height,
            .duration = 0,
        });
        w.next_shot += 1;
    } else {
        const slot: u32 = for (w.data.weapons, 0..) |item, i| {
            if (item.owner == owner) break @intCast(i);
        } else return error.MissingPowerWeapon;
        const id = s.attack.?;
        if (s.kind == .SuperMonkeyStorm) {
            const pulse = @import("../towers/abilities/ability.zig").Pulse{ .attack = id, .tags = 0, .include = false };
            try pulse.fire(w, slot);
            try w.flush();
        } else {
            const attack = w.attack(id);
            try w.addShot(.{
                .id = w.next_shot,
                .weapon = slot,
                .attack = id,
                .pos = pos,
                .origin = pos,
                .height = height,
                .dir = .{},
                .ttl = attack.duration(&w.rng),
                .pierce = attack.pierce,
                .step = attack.step,
                .radius = attack.radius,
            });
            w.next_shot += 1;
        }
    }
    try m.harvest(w);
}

pub fn remaining(m: *const Match, k: Kind) u32 {
    return switch (k) {
        .MonkeyBoost => m.powers.boost_due -| m.clock,
        .DartTime => m.powers.dart_due -| m.clock,
        .Thrive => m.powers.thrive_rounds,
        else => 0,
    };
}

const Observed = struct {
    power: Kind,
    stock: u32,
    price: u32,
    available: bool,
    between: bool,
    remaining: u32,
};

pub fn observe(m: *const Match, a: std.mem.Allocator) !?[]const Observed {
    const powers = m.data().powers;
    if (powers.len == 0) return null;
    const rows = try a.alloc(Observed, powers.len);
    for (rows, powers) |*r, *s| r.* = .{
        .power = s.kind,
        .stock = m.powers.stock[@backingInt(s.kind)],
        .price = s.price,
        .available = m.powers.available(m, s),
        .between = s.between,
        .remaining = remaining(m, s.kind),
    };
    return rows;
}
