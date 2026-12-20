//! Standard and Prime Tech Bots each own their links and ambush controls.
//! Trigger the same activation path as a validated direct command.
const std = @import("std");
const sim = @import("../sim/match.zig");
const Match = sim.Match;
const Tower = sim.Tower;
const Slot = @import("../towers/abilities/casting.zig").Slot;
const Vec = @import("../core/track.zig").Vec;
const maps = @import("../maps/maps.zig");

pub const Spec = @import("../catalog/types/techbot.zig").Spec;

pub const Device = struct {
    linked: i64 = -1,
    extra: [2]i64 = .{ -1, -1 },
    radius: f32 = 0,
    zone: ?Vec = null,
    sentries: [5]Vec = @splat(.{}),
    count: u8 = 0,
    manual: bool = false,
    inside: bool = false,
    pending: bool = false,
    last: u32 = 0,

    fn includes(d: *const Device, id: i64) bool {
        return id >= 0 and (d.linked == id or d.extra[0] == id or d.extra[1] == id);
    }
    fn forget(d: *Device, id: i64) void {
        if (d.linked == id) {
            d.linked = d.extra[0];
            d.extra[0] = d.extra[1];
        } else if (d.extra[0] == id) d.extra[0] = d.extra[1] else if (d.extra[1] != id) return;
        d.extra[1] = -1;
    }
    fn append(d: *Device, id: i64, capacity: u8) void {
        if (id < 0) {
            d.linked = -1;
            d.extra = @splat(-1);
            return;
        }
        // TechBotLink.LinkTower (1196bd0) drops the oldest link first.
        if (d.linked >= 0 and (capacity == 1 or d.extra[capacity - 2] >= 0)) d.forget(d.linked);
        if (d.linked < 0) d.linked = id else if (d.extra[0] < 0) d.extra[0] = id else d.extra[1] = id;
    }
    fn point(d: *const Device, i: usize) Vec {
        return if (i == 0) d.zone.? else d.sentries[i - 1];
    }
    fn armed(d: *const Device, m: *const Match) bool {
        if (d.zone == null) return true;
        const world = if (m.world) |*w| w else return false;
        for (world.bloons.items) |b| {
            if (b.hp == 0) continue;
            for (0..d.count) |i| if (b.pos.sub(d.point(i)).len2() <= d.radius * d.radius) return true;
        }
        return false;
    }
};

pub fn configure(m: *Match, t: *Tower, spec: Spec) void {
    if (t.techbot == null) t.techbot = .{};
    const d = &t.techbot.?;
    d.radius = if (spec.sentries > 0) spec.range else spec.ambush;
    if (spec.radius) m.powers.radial = true;
}

// A linked cooldown changes the native speed scale, before the global cap.
pub fn bonus(m: *const Match, owner: i64) f32 {
    if (m.powers.links == 0) return 0;
    for (m.towers.items) |*t| if (t.techbot) |*d| {
        if (d.includes(owner)) return m.profile(t).tech.?.cooldown_speed - 1;
    };
    return 0;
}

// TechBotLink.DoesTowerHaveValidAbilities (11951f0). Direct-input
// abilities require a saved custom target and cannot be cast blindly.
fn automatic(slot: *const Slot) bool {
    // TechBotLinkModel..cctor (1605090) populates the direct-link
    // exclusion list. Radius activation has two additional exclusions.
    for ([_][]const u8{
        "Redeploy",         "Blood Sacrifice",      "Vine Rupture",       "Door Gunner", "Deploy",
        "Darkshift",        "ChampionDarkshift",    "Emergency Unlock",   "Spirit Walk", "Transform Ability",
        "Teleport",         "LeapingSmash",         "Link",               "Unlink",      "Ambush Tech",
        "HovercraftDeploy", "HovercraftDoorGunner", "ComortaratedStrike",
    }) |name| if (std.mem.eql(u8, name, slot.spec.name)) return false;
    return slot.effect(.tech) == null and slot.spec.passive.len == 0 and !slot.spec.hidden and slot.spec.supported() and
        slot.points() == 0 and !slot.needsTower();
}

pub fn canLink(m: *const Match, bot: *const Tower, target: i64) bool {
    const device = bot.techbot orelse return @import("../economy/farmer.zig").canLink(m, bot, target);
    if (bot.lifted or maps.blocked(m, bot)) return false;
    if (target == -1) return device.linked >= 0;
    const t = m.tower(target) orelse return false;
    if (t.id == bot.id or t.lifted or maps.blocked(m, t)) return false;
    for ([_][]const u8{ "TechBot", "DungeonStatue", "AmbushBot" }) |name| if (std.mem.eql(u8, name, m.data().shop[t.shop].name)) return false;
    for (m.towers.items) |*other| if (other.techbot) |d| {
        if (d.includes(target)) return false;
    };
    for (m.abilities.slots.items) |*slot| {
        if (slot.owner == target and automatic(slot)) return true;
    }
    return false;
}

pub fn link(m: *Match, q: sim.Action) !void {
    const bot = m.tower(q.id) orelse return error.UnknownTower;
    if (q.points != 0 or !canLink(m, bot, q.target)) return error.InvalidTechLink;
    if (bot.techbot == null) return @import("../economy/farmer.zig").link(m, bot, q.target);
    const d = &bot.techbot.?;
    if (d.linked < 0) m.powers.links += 1;
    if (q.target < 0) m.powers.links -= 1;
    d.append(q.target, m.profile(bot).tech.?.capacity);
    m.refresh();
}

pub fn canAmbush(m: *const Match, bot: *const Tower, point: ?Vec) bool {
    const d = bot.techbot orelse return false;
    if (d.radius <= 0 or bot.lifted or maps.blocked(m, bot)) return false;
    const pos = point orelse return d.zone != null;
    for (0..d.count) |i| if (pos.sub(d.point(i)).len2() == 0) return false;
    const cap = m.profile(bot).tech.?.sentries;
    if (cap != 0 and d.count >= cap) return false;
    return @abs(pos.x) <= 150 and @abs(pos.y) <= 116;
}

pub fn ambush(m: *Match, q: sim.Action) !void {
    const bot = m.tower(q.id) orelse return error.UnknownTower;
    const point = if (q.points == 1) q.pos else null;
    if (q.points > 1 or !canAmbush(m, bot, point)) return error.InvalidAmbush;
    const d = &bot.techbot.?;
    if (point != null and d.zone != null and m.profile(bot).tech.?.sentries != 0) {
        d.sentries[d.count - 1] = point.?;
        d.count += 1;
    } else {
        d.zone = point;
        d.inside = false;
        d.pending = false;
        d.count = @intFromBool(point != null);
        d.sentries = @splat(.{});
    }
}

pub fn remove(m: *Match, id: i64) void {
    for (m.towers.items) |*bot| if (bot.techbot) |*d| {
        if (d.linked < 0) continue;
        if (bot.id == id) d.append(-1, 1) else d.forget(id);
        if (d.linked < 0) m.powers.links -= 1;
    };
}

// TechBotLink.Process (1198f50) checks AmbushTech before consulting the
// linked ability's active state and cooldown (1198c10, 1199cf0). Gathering
// the list by ID keeps it stable if an activation spawns another tower.
fn cast(m: *Match, slot: *Slot, force: bool) !bool {
    if (!automatic(slot) or slot.active(m)) return false;
    const prior = slot.timer.remaining;
    if (force) slot.timer.remaining = 0;
    if (!slot.usable(m)) {
        slot.timer.remaining = prior;
        return false;
    }
    const q = sim.Action{ .op = @backingInt(sim.Op.ability), .id = slot.id };
    @import("../towers/abilities/activate.zig").use(m, q) catch |err| {
        slot.timer.remaining = prior;
        return err;
    };
    return true;
}

fn echo(m: *Match, d: Device, name: []const u8) !void {
    var i: usize = 0;
    while (i < m.abilities.slots.items.len) : (i += 1) {
        const slot = &m.abilities.slots.items[i];
        if (d.includes(slot.owner) or !std.mem.eql(u8, slot.spec.name, name)) continue;
        _ = try cast(m, slot, false);
    }
}

fn eligible(m: *const Match, pos: Vec, range: f32, owner: i64) bool {
    const t = m.tower(owner) orelse return false;
    return t.techbot == null and !t.lifted and !maps.blocked(m, t) and pos.sub(t.pos).len2() <= range * range;
}

fn run(m: *Match, t: *const Tower, direct: bool, end: u32) !u32 {
    const d = t.techbot.?;
    const p = m.profile(t).tech.?;
    const pos = t.pos;
    const range = t.range;
    const force = direct and p.timer != 0;
    var stop = end;
    var j: usize = 0;
    while (j < m.abilities.slots.items.len) : (j += 1) {
        const slot = &m.abilities.slots.items[j];
        if (!automatic(slot) or !slot.timer.enabled) continue;
        if (force) {
            if (!eligible(m, pos, range, slot.owner) or slot.active(m)) continue;
            const id = slot.id;
            const roll = m.world.?.rng.between(0, 100);
            if (try cast(m, slot, true) and @as(f32, @floatFromInt(roll)) < p.skip) {
                if (m.abilities.get(id)) |used| used.timer.remaining = 0;
            }
            continue;
        }
        if (!d.includes(slot.owner) and !(p.radius and eligible(m, pos, range, slot.owner))) continue;
        if (slot.timer.remaining > 0 and slot.timer.charges == 0 and slot.timer.scrapper == @import("../catalog/model.zig").none) {
            const ticks: u32 = @intFromFloat(@max(1, @floor(slot.timer.remaining * @import("../towers/abilities/ability.zig").scale(&slot.timer, null))));
            stop = @min(stop, m.tick +| ticks);
            continue;
        }
        stop = @min(stop, m.tick + 1);
        if (!direct and d.zone != null) {
            if (d.inside and slot.usable(m)) m.tower(t.id).?.techbot.?.pending = true;
            continue;
        }
        const name = slot.spec.name;
        if (try cast(m, slot, false) and p.echo) try echo(m, d, name);
    }
    return stop;
}

// Zone entry is published after the link's process slot. An immediate
// linked attack fires after the normal weapons, before its first travel.
pub fn trigger(m: *Match) !void {
    var i: usize = 0;
    while (i < m.towers.items.len) : (i += 1) {
        const bot = &m.towers.items[i];
        const d = bot.techbot orelse continue;
        if (!d.pending) continue;
        bot.techbot.?.pending = false;
        const p = m.profile(bot).tech.?;
        const pos = bot.pos;
        const range = bot.range;
        var j: usize = 0;
        while (j < m.abilities.slots.items.len) : (j += 1) {
            const slot = &m.abilities.slots.items[j];
            if (!slot.timer.enabled or !slot.usable(m) or !automatic(slot)) continue;
            if (!d.includes(slot.owner) and !(p.radius and eligible(m, pos, range, slot.owner))) continue;
            const name = slot.spec.name;
            // Activation can rebuild the bound world, invalidating its arena.
            const a = std.heap.smp_allocator;
            var previous = try m.world.?.fires.clone(a);
            defer previous.deinit(a);
            const arena = m.current;
            if (!try cast(m, slot, false)) continue;
            if (m.current != arena) {
                const w = &m.world.?;
                try w.fires.insertSlice(w.alloc, 0, previous.items);
            }
            if (p.echo) try echo(m, d, name);
        }
    }
}

pub fn abilityDamage(m: *const Match, target: *const Tower, out: *@import("../towers/variants.zig").Effects) !void {
    for (m.towers.items) |*t| if (t.techbot) |*d| {
        if (!d.includes(target.id)) continue;
        const cfg = m.profile(t).tech.?;
        if (cfg.linked_damage != 1) try out.add(.damageMultiplier, cfg.linked_damage);
    };
}

pub fn activate(m: *Match, t: *Tower) anyerror!void {
    try m.ensureBound();
    _ = try run(m, t, true, m.tick);
}

pub fn process(m: *Match, end: u32) !u32 {
    var stop = end;
    var i: usize = 0;
    while (i < m.towers.items.len) : (i += 1) {
        const bot = &m.towers.items[i];
        const d = if (bot.techbot) |*device| device else continue;
        const p = m.profile(bot).tech.?;
        if ((d.linked < 0 and !p.radius) or bot.lifted or d.manual or maps.blocked(m, bot)) continue;
        // TechLinkActivateRadius.Process (119cdc0) tests strictly after the
        // interval and rolls once for all linked abilities (119ce50).
        if (p.timer != 0 and d.linked >= 0) {
            if (m.tick -| d.last > p.timer) {
                d.last = m.tick;
                if (@as(f32, @floatFromInt(m.world.?.rng.between(0, 100))) < p.chance) {
                    for (m.abilities.slots.items) |*slot| {
                        if (d.includes(slot.owner)) slot.timer.remaining = @max(0, slot.timer.remaining - p.reduction);
                    }
                }
            }
            stop = @min(stop, d.last +| p.timer +| 1);
        }
        stop = try run(m, bot, false, stop);
        if (d.zone != null) {
            d.inside = d.armed(m);
        }
    }
    return stop;
}
