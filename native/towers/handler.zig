//! BeastHandlerLeash.IsTowerValidForMerge (10246a0), UpdatePowerMutator
//! (10284a0) and BeastHandlerUpgradeLock.IsUpgradeBlocked (1029ea0).
const std = @import("std");
const match = @import("../sim/match.zig");
const Tower = match.Tower;
const Match = match.Match;
const deploy = @import("deployment.zig");
const site = @import("../maps/placement.zig");
const Vec = @import("../core/track.zig").Vec;
const falcon = @import("falcon.zig");
const World = @import("../sim/world.zig").World;
const Allocator = std.mem.Allocator;
const within = @import("support.zig").within;

pub const Model = struct {
    path: u32,
    tier: u32,
    power: u32,
    maximum: u32,
    count: u32,
    rate: f32,
    pierce: f32,
    damage: f32,
    speed: f32,
    stun: f32,
    knockback: f32,
    enabled: bool,
};

pub const Config = struct {
    layouts: [2]?deploy.Layout,
    reach: f32,
    pets: []const Model,
    large: u64,
    excluded: []const u32,

    pub fn validate(c: *const Config, weapons: usize, areas: usize) !void {
        if (c.pets.len > weapons or c.pets.len > 2) return error.InvalidHandler;
        var seen: [3]bool = @splat(false);
        for (c.pets) |p| {
            if (p.path >= 3 or seen[p.path] or p.tier == 0 or p.tier > 5 or p.maximum < p.power or p.maximum > 65535) return error.InvalidHandler;
            seen[p.path] = true;
        }
        for (c.layouts) |q| if (q) |layout| try layout.validate(areas);
    }

    pub fn spec(c: *const Config, path: u32) ?*const Model {
        for (c.pets) |*p| if (p.path == path) return p;
        return null;
    }
};

pub const Pet = struct {
    pos: Vec,
    height: f32,
    parent: ?i64 = null,
    power: u32 = 0,
    required: u32 = 0,
    selected: ?falcon.Drop = null,

    pub fn fraction(pet: *const Pet, spec: *const Model) f32 {
        if (pet.power <= spec.power or spec.maximum == spec.power) return 0;
        return @as(f32, @floatFromInt(pet.power - spec.power)) / @as(f32, @floatFromInt(spec.maximum - spec.power));
    }
};

pub const State = struct {
    pets: [3]?Pet = @splat(null),
    layouts: [2]?deploy.Layout = @splat(null),
    sites: [2]?deploy.Pattern = @splat(null),

    pub fn clone(self: *const State, alloc: Allocator) !*State {
        const copy = try alloc.create(State);
        copy.* = self.*;
        for (&copy.sites) |*row| if (row.*) |*p| {
            p.options = try alloc.dupe(deploy.Candidate, p.options);
        };
        return copy;
    }

    pub fn configure(m: *Match, t: *Tower, c: *const Config) !void {
        const a = m.storage.allocator();
        if (t.handler == null) {
            t.handler = try a.create(State);
            t.handler.?.* = .{};
        }
        const h = t.handler.?;
        for (c.layouts, 0..) |row, i| {
            const layout = row orelse continue;
            if (h.layouts[i]) |prior| {
                if (prior.start == layout.start and prior.end == layout.end and prior.spacing == layout.spacing and
                    prior.ideal == layout.ideal and prior.radius == layout.radius) continue;
            }
            h.layouts[i] = layout;
            h.sites[i] = try deploy.Pattern.create(m, t.pos, @intCast(i), layout);
        }
        for (c.pets) |p| {
            if (h.pets[p.path] != null) continue;
            var pet = Pet{ .pos = t.pos, .height = t.terrain.height };
            if (p.path < 2) if (h.sites[p.path]) |locations| {
                const options = try locations.targets(m, m.output.allocator());
                if (options.len > 0) {
                    const point = options[@intFromBool(options.len > 1)];
                    pet.pos = point.pos;
                    pet.height = point.height;
                }
            };
            h.pets[p.path] = pet;
        }
    }
};

fn contributes(m: *const Match, source: *const Tower, target: i64, path: u32) bool {
    var current = source;
    for (0..m.towers.items.len) |_| {
        const h = current.handler orelse return false;
        const pet = h.pets[path] orelse return false;
        const parent = pet.parent orelse return false;
        if (parent == target) return true;
        current = m.tower(parent) orelse return false;
    }
    return false;
}

pub fn refresh(m: *Match) void {
    for (m.towers.items) |*t| {
        const h = t.handler orelse continue;
        const c = &m.profile(t).handler.?;
        for (c.pets) |*spec| {
            const path = spec.path;
            const pet = &h.pets[path].?;
            if (pet.parent) |parent| if (m.tower(parent) == null) {
                pet.parent = null;
            };
            pet.power = spec.power;
            pet.required = if (spec.tier < 5) spec.count else 0;
            for (m.towers.items) |*other| {
                if (other == t or !contributes(m, other, t.id, path)) continue;
                const contributor = m.profile(other).handler.?.spec(path) orelse continue;
                pet.power = @min(spec.maximum, pet.power + contributor.power);
                if (other.tiers[path] == spec.tier) pet.required -|= 1;
            }
            if (pet.selected) |drop| if (!inTerritory(m, t, path, drop.point, 2)) {
                pet.selected = null;
            };
        }
    }
}

pub fn allowed(m: *const Match, t: *const Tower, path: u32) bool {
    const h = t.handler orelse return true;
    if (h.pets[path]) |pet| {
        if (pet.parent) |id| {
            const parent = m.tower(id) orelse return false;
            return t.tiers[path] < parent.tiers[path];
        }
        return pet.required == 0;
    }
    if (path == 0) if (h.sites[0]) |c| return c.options.len > 0;
    if (path == 2) {
        for (m.data().setup.centers) |p| if (within(t.pos, p, m.profile(t).handler.?.reach)) return true;
        return false;
    }
    return true;
}

fn inTerritory(m: *const Match, t: *const Tower, path: u32, pos: Vec, extra: f32) bool {
    if (within(t.pos, pos, t.range + extra)) return true;
    for (m.towers.items) |*other| {
        if (other != t and other.handler != null and within(other.pos, pos, other.range + extra) and contributes(m, other, t.id, path)) return true;
    }
    return false;
}

fn destination(m: *const Match, t: *const Tower, desired: ?Vec) ?falcon.Drop {
    var best: f32 = std.math.inf(f32);
    var result: ?falcon.Drop = null;
    for (m.data().setup.paths, m.catalog.caches, 0..) |path, cache, i| {
        var start: f32 = 0;
        while (start < path.length) : (start += 7) {
            const end = @min(start + 7, path.length);
            const middle = (start + end) * 0.5;
            const pos = if (cache.count > 0) cache.sample(middle) else path.point(cache, middle);
            if (!inTerritory(m, t, 2, pos, 2)) continue;
            const score = if (desired) |p| p.sub(pos).len2() else middle - path.leak;
            if (score >= best) continue;
            best = score;
            result = .{ .path = @intCast(i), .point = pos, .middle = middle, .end = end };
        }
    }
    return result;
}

pub fn release(m: *Match, owner: i64) void {
    const w = if (m.world) |*world| world else return;
    for (w.cycles, w.data.weapons) |*cycle, slot| {
        if (slot.owner != owner) continue;
        const bird = cycle.bird orelse continue;
        for (bird.carried) |id| if (w.indexOf(id)) |i| {
            w.bloons.items[i].lift = null;
        };
        cycle.bird = null;
    }
}

pub fn canMerge(m: *const Match, t: *const Tower, other: *const Tower, path: u32) bool {
    if (t == other or path >= 3) return false;
    const source = t.handler orelse return false;
    const target = other.handler orelse return false;
    const sender = source.pets[path] orelse return false;
    const recipient = target.pets[path] orelse return false;
    const spec = m.profile(other).handler.?.spec(path) orelse return false;
    return sender.parent == null and recipient.parent == null and spec.enabled and
        spec.tier >= t.tiers[path] and recipient.power < spec.maximum and !contributes(m, other, t.id, path);
}

// Preview a move without changing the merge tree or refreshing support.
pub fn move(m: *const Match, t: *const Tower, path: u32, pos: Vec) !Pet {
    if (path >= 3 or t.handler == null) return error.InvalidPet;
    const h = t.handler.?;
    var pet = h.pets[path] orelse return error.InvalidPet;
    if (pet.parent != null) return error.MergedPet;
    if (!inTerritory(m, t, path, pos, 0)) return error.OutsideRange;
    if (path == 2) {
        pet.selected = destination(m, t, pos) orelse return error.MissingTrack;
    } else {
        const layout = h.layouts[path] orelse return error.InvalidPet;
        const tile = site.location(m.data().setup.terrain.areas, layout.surfaces, 0, .{ .radius = layout.radius }, &.{}, pos, .{}) orelse return error.InvalidPetTerrain;
        pet.pos = pos;
        pet.height = tile.height;
    }
    return pet;
}

pub fn command(m: *Match, t: *Tower, q: match.Action, merge: bool) !void {
    if (q.path >= 3 or t.handler == null) return error.InvalidPet;
    const h = t.handler.?;
    const pet = if (h.pets[q.path]) |*p| p else return error.InvalidPet;
    if (pet.parent != null) return error.MergedPet;
    if (merge) {
        const target = m.tower(q.target) orelse return error.UnknownTower;
        if (!canMerge(m, t, target, q.path)) return error.IncompatibleHandler;
        if (q.path == 2) release(m, t.id);
        pet.parent = target.id;
    } else pet.* = try move(m, t, q.path, q.pos);
    m.refresh();
}

pub fn nest(m: *const Match, t: *const Tower, a: Allocator, rules: falcon.Rules, old: ?*const World) !falcon.Nest {
    var territory: std.ArrayList(falcon.Flight) = .empty;
    try territory.append(a, .{ .pos = t.pos, .reach = t.range });
    for (m.towers.items) |*other| {
        if (other != t and contributes(m, other, t.id, 2)) try territory.append(a, .{ .pos = other.pos, .reach = other.range });
    }
    const target = t.handler.?.pets[2].?.selected orelse destination(m, t, null);
    var home = territory.items[0];
    if (target) |drop| if (rules.adjacent) {
        for (territory.items[1..]) |q| {
            if (q.pos.sub(drop.point).len2() < home.pos.sub(drop.point).len2()) home = q;
        }
    };
    var initial = falcon.State{ .pos = .{ .x = std.math.clamp(t.pos.x, -150, 150), .y = std.math.clamp(t.pos.y - rules.offset, -116, 116) } };
    if (old) |w| {
        for (w.cycles, w.data.weapons) |cycle, slot| {
            if (slot.owner == t.id and cycle.bird != null) {
                initial = cycle.bird.?;
                initial.carried = try a.dupe(u32, initial.carried);
                break;
            }
        }
    }
    return .{ .territory = territory.items, .home = home, .selected = target, .initial = initial };
}

pub fn scale(cfg: *const Config, spec: *const Model, pet: *const Pet, effects: *@import("variants.zig").Effects) !void {
    const fraction = pet.fraction(spec);
    if (fraction == 0) return;
    const damage = @trunc(fraction * spec.damage);
    try effects.add(.damage, damage);
    try effects.add(.pierce, fraction * spec.pierce);
    try effects.add(.petRate, fraction * spec.rate);
    if (spec.speed != 0) try effects.add(.petSpeed, fraction * spec.speed);
    if (spec.stun > 0) try effects.add(.petStun, @trunc(damage / spec.stun));
    if (spec.knockback != 0) try effects.add(.petKnockback, fraction * spec.knockback);
    if (fraction == 1) try effects.append(.{ .kind = .petPromote, .value = @floatFromInt(spec.tier), .additive = @floatFromInt(spec.path), .handler = cfg });
}
