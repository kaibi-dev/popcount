//! Temporary tower mutators from AbilityModel. Keep the parameters in the
//! immutable catalog, and keep only recipient, stacking and expiry in a match.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");
const match = @import("../sim/match.zig");
const Match = match.Match;
const Tower = match.Tower;
const powers = @import("../powers/powers.zig");
const Effect = powers.Effect;
const variants = @import("variants.zig");
const support = @import("support.zig");
const within = support.within;
const Tag = std.meta.Tag(Effect);

// The primary buff and the Paragon area have distinct durations.
// Re-evaluate membership on placement, sale, relocation and expiry.
pub const Zone = struct {
    owner: i64,
    target: i64,
    until: u32,
    spec: powers.Overclock,
};
fn area(m: *const Match, t: *const Tower) ?powers.Overclock {
    const z = m.abilities.overclock orelse return null;
    if (!support.permits(m, t, .ordinary) or t.paragon != null or z.target == t.id or find(m, t.id, .overclock) != null) return null;
    const center = m.tower(z.target) orelse return null;
    return if (within(t.pos, center.pos, z.spec.radius)) z.spec else null;
}

pub const Grant = struct {
    target: i64,
    effect: *const Effect,
    until: u32,
    count: u32 = 1,
    shutoff: bool = false,

    fn covers(g: Grant, m: *const Match, t: *const Tower) bool {
        const q = g.effect.zone;
        const source = m.tower(g.target) orelse return false;
        return (q.own or source.id != t.id) and !source.lifted and t.paragon == null and within(t.pos, source.pos, source.range);
    }

    // Persistent support zones retain a single source. Recheck occupants
    // after placement or relocation, with unique mutation IDs applied once.
    pub fn applies(g: Grant, m: *const Match, t: *const Tower) bool {
        const mutation = switch (g.effect.*) {
            .zone => |q| support.Mutation.classify(q.name),
            .arms => |q| support.Mutation.classify(q.name),
            else => .ordinary,
        };
        if (!support.permits(m, t, mutation)) return false;
        if (g.kind() != .zone or !g.effect.zone.follow) return g.target == t.id;
        if (!g.covers(m, t)) return false;
        for (m.abilities.grants.items) |other| {
            if (other.target >= g.target or other.kind() != .zone or !other.effect.zone.follow) continue;
            if (matches(other.effect.zone.name, g.effect.zone.name) and other.covers(m, t)) return false;
        }
        return true;
    }

    pub fn kind(g: Grant) Tag {
        return std.meta.activeTag(g.effect.*);
    }
};

fn matches(x: []const u8, y: []const u8) bool {
    return std.mem.eql(u8, x, y);
}

pub fn included(mask: u64, target: *const Tower) bool {
    return mask & (@as(u64, 1) << @intCast(target.shop)) != 0;
}

pub fn find(m: *const Match, id: i64, kind: Tag) ?*Grant {
    for (m.abilities.grants.items) |*g| if (g.target == id and g.kind() == kind) return g;
    return null;
}

pub fn put(m: *Match, target: i64, effect: *const Effect, duration: u32) !void {
    const grants = &m.abilities.grants;
    var next = Grant{ .target = target, .effect = effect, .until = if (duration == 0) model.none else m.clock +| duration };
    for (grants.items) |*g| {
        if (g.target != target or g.kind() != next.kind()) continue;
        switch (effect.*) {
            .club => |q| if (g.effect.club.damage > q.damage) return,
            .ultra => |q| next.count = @min(q.limit, g.count +| 1),
            .zone => |q| if (!matches(q.name, g.effect.zone.name)) continue,
            // MutateTower (114d5f0) removes CTA before applying Homeland.
            // The reverse transition is forbidden while Homeland is active.
            .arms => |q| if (!matches(q.name, "HomelandDefense") and matches(g.effect.arms.name, "HomelandDefense") and g.until > m.clock) return,
            else => {},
        }
        g.* = next;
        return;
    }
    try grants.append(m.storage.allocator(), next);
}

const Candidate = struct {
    id: i64,
    distance: f32,

    fn before(_: void, l: Candidate, r: Candidate) bool {
        return l.distance < r.distance;
    }
};

fn nearest(m: *Match, source: *const Tower, e: *const Effect) !void {
    var candidates: [graph.max_towers]Candidate = undefined;
    var n: usize = 0;
    for (m.towers.items) |*t| {
        if (source.id == t.id) continue;
        switch (e.*) {
            .club => |q| {
                if (t.shop != source.shop or t.tiers[1] > 4 or @max(t.tiers[0], t.tiers[2]) > q.maxTier) continue;
            },
            .biohack => |q| if (!@import("heroes/benjamin.zig").accepts(q, m, t)) continue,
            .morph => |q| {
                if (!included(q.towers, t) or t.tier() > q.maxTier or t.worth > q.maxCost or
                    find(m, t.id, .morph) != null or (q.excluded and find(m, t.id, .club) != null)) continue;
            },
            else => unreachable,
        }
        candidates[n] = .{ .id = t.id, .distance = t.pos.sub(source.pos).len2() };
        n += 1;
    }
    @import("../core/stable_sort.zig").sort(Candidate, candidates[0..n], {}, Candidate.before);
    const club = e.* == .club;
    const duration, const limit = switch (e.*) {
        .club => |q| .{ q.duration, q.count - 1 },
        .morph => |q| .{ q.duration, q.limit },
        .biohack => |q| .{ q.duration, q.count },
        else => unreachable,
    };
    if (club) try put(m, source.id, e, duration);
    for (candidates[0..@min(n, limit)]) |c| try put(m, c.id, e, duration);
}

pub fn apply(m: *Match, source: *const Tower, target: ?*const Tower, e: *const Effect) !void {
    switch (e.*) {
        .club, .morph, .biohack => try nearest(m, source, e),
        .pointer => |q| for (m.towers.items) |*t| {
            if (included(q.towers, t)) try put(m, t.id, e, q.duration);
        },
        .artillery => |q| for (m.towers.items) |*t| {
            if (!included(q.towers, t)) continue;
            // ArtilleryCommand.Activate (1148fe0), Ability.ClearCooldown
            // (11259b0). Round/game use counters survive the reset.
            for (m.abilities.slots.items) |*s| if (s.owner == t.id) {
                s.timer.remaining = 0;
                s.timer.charges = s.timer.extra;
            };
            if (q.duration > 0) try put(m, t.id, e, q.duration);
        },
        .arms => |q| {
            for (m.towers.items) |*t| {
                if (t.id == source.id or (q.local and !within(t.pos, source.pos, source.range))) continue;
                try put(m, t.id, e, q.duration);
            }
            // Activate / FakeActivate (114cca0, 114d4c0) resets every CTA
            // lifespan, even when there were no recipients in range.
            for (m.abilities.slots.items) |*slot| {
                const arms = slot.effect(.arms) orelse continue;
                if (!matches(arms.arms.name, "HomelandDefense")) slot.timer.until = m.clock +| q.duration;
            }
        },
        .resist => |q| for (m.towers.items) |*t| {
            if (within(t.pos, source.pos, source.range)) try put(m, t.id, e, q.duration);
        },
        .zone => |q| {
            if (q.follow) return put(m, source.id, e, q.duration);
            towers: for (m.towers.items) |*t| {
                if (!q.own and source == t or q.local and !within(t.pos, source.pos, source.range)) continue;
                if ((q.water and !t.terrain.water) or !included(q.base, t)) continue;
                for (q.tiers, 0..) |pair, i| if (t.tiers[i] < pair[0] or t.tiers[i] > pair[1]) continue :towers;
                try put(m, t.id, e, q.duration);
            }
        },
        .eruption => |q| try put(m, source.id, e, q.duration),
        .overcharge => |q| {
            try put(m, source.id, e, q.step);
            find(m, source.id, .overcharge).?.count = q.max;
        },
        .light => |q| try put(m, source.id, e, q.duration),
        .frostbite => |q| try put(m, source.id, e, q.duration),
        .shells => |q| try put(m, source.id, e, q.duration),
        .explosion => |q| try put(m, source.id, e, q.duration),
        .zap => |q| try put(m, source.id, e, q.duration),
        .takeAim => |q| try put(m, target.?.id, e, q.duration),
        .increaseRange => |q| try put(m, source.id, e, q.duration),
        .turbo => |q| try put(m, source.id, e, q.duration),
        .bombBuff => |q| if (q.damage != 0 and q.duration != 0) try put(m, source.id, e, q.duration),
        .overclock => |q| {
            const t = target.?;
            const duration: f32 = @floatFromInt(q.duration);
            // Overclock.Activate (117e390) uses the last entry for every hero.
            const tier = if (m.profile(t).hero != null) q.tiers.len - 1 else @min(t.tier(), q.tiers.len - 1);
            const scale = if (t.paragon != null) q.paragon else q.tiers[tier];
            try put(m, t.id, e, @intFromFloat(duration * scale));
            if (q.paragon > 0) m.abilities.overclock = .{ .owner = source.id, .target = t.id, .until = m.clock +| q.zone, .spec = q };
        },
        .ultra => try put(m, target.?.id, e, 0),
        else => return error.UnsupportedGrant,
    }
}

fn village(m: *const Match, t: *const Tower) bool {
    return matches(m.data().shop[t.shop].name, "MonkeyVillage");
}

pub fn morph(m: *const Match, t: *const Tower) ?*const powers.Morph {
    if (!support.permits(m, t, .ordinary)) return null;
    const g = find(m, t.id, .morph) orelse return null;
    return &g.effect.morph;
}

pub fn range(m: *const Match, t: *const Tower, raw: f32) f32 {
    var r = raw;
    if (area(m, t)) |q| if (village(m, t)) {
        r *= q.village;
    };
    for (m.abilities.grants.items) |g| {
        if (!g.applies(m, t)) continue;
        switch (g.effect.*) {
            .club => |q| r = @max(r, q.reach),
            .light => |q| r *= q.scale,
            .sacrifice => |q| r += r * (q.reach + q.extra(g.count)),
            .takeAim => |q| r *= q.factor,
            .increaseRange => |q| r = r * q.factor + q.add,
            .zone => |q| if (q.buff.kind == .rangeAdd) {
                r += q.buff.value;
            },
            .overclock => |q| if (village(m, t)) {
                r *= q.village;
            },
            .ultra => |q| if (village(m, t)) {
                r *= stacked(q.village, g.count);
            },
            else => {},
        }
    }
    return r;
}

pub fn effects(m: *const Match, t: *const Tower, out: *variants.Effects, orbiting: bool) !void {
    if (area(m, t)) |q| {
        if (village(m, t)) try out.add(.rangeScale, q.village) else try out.add(.rate, q.rate);
    }
    for (m.abilities.grants.items) |g| {
        if (!g.applies(m, t)) continue;
        if (t.paragon != null) switch (g.effect.*) {
            .eruption, .overcharge, .turbo, .overclock => {},
            else => continue,
        };
        switch (g.effect.*) {
            .eruption => |q| try out.add(.eruption, q.life),
            .overcharge => |q| try out.add(.rate, @floatCast(std.math.pow(f64, q.multiplier, @floatFromInt(g.count)))),
            .turbo => |q| {
                if (q.camo) try out.add(.visibility, 1);
                try out.add(.rate, q.rate);
                try out.add(.damage, q.damage);
                try out.add(.radius, q.radius);
            },
            .club => |*q| try out.append(.{ .kind = .club, .value = 0, .club = q }),
            .bombBuff => |q| try out.add(.bombDamage, q.damage),
            .biohack => |q| if (!g.shutoff) try out.add(.damage, q.damage),
            .light => |*q| try out.append(.{ .kind = .light, .value = q.scale, .light = q }),
            // AbilityCreateTower.Activate (1121710) copies only mutators
            // with includeSubTowers. Blood Sacrifice (114aea0) is local.
            .sacrifice => |q| if (!orbiting) {
                const extra = q.extra(g.count);
                try out.add(.rate, 1 - (q.rate + extra));
                try out.add(.rangeScale, 1 + q.reach + extra);
            },
            .frostbite => |q| {
                try out.add(.damageType, @floatFromInt(q.immune));
                try out.add(.detonate, q.damage);
            },
            .shells => |*q| {
                try out.add(.damageType, @floatFromInt(q.immune));
                try out.append(.{ .kind = .shells, .value = 0, .shells = q });
            },
            .explosion => |q| try out.add(.explosion, @floatFromInt(q.damage)),
            .pointer => |q| try out.add(.cursorAccuracy, q.accuracy),
            .emergency => |q| try out.add(.swivel, q.swivel),
            .artillery => {
                try out.add(.commander, 2);
                try out.add(.pierceScale, 2);
            },
            .arms => |q| {
                try out.add(.rate, 1 / q.factor);
                try out.add(.pierceScale, q.factor);
            },
            .zone => |*q| {
                // RangeSupport.MutatorTower.Mutate (10a3210) extends straight
                // projectile lifetime by the extra range divided by speed.
                if (q.buff.kind == .rangeAdd) {
                    try out.append(.{ .kind = .range, .value = 0, .additive = q.buff.value });
                } else try out.append(.{ .kind = q.buff.kind, .value = q.buff.value, .bounce = if (q.buff.bounce) |*p| p else null, .modifier = if (q.buff.modifier) |*p| p else null });
                if (q.normal) try out.add(.damageType, 0);
            },
            .increaseRange => |q| {
                try out.add(.rangeScale, q.factor);
                try out.add(.rangeAdd, q.add);
            },
            .takeAim => |q| {
                try out.add(.rangeScale, q.factor);
                try out.add(.visibility, 1);
                try out.add(.spread, q.spread);
                try out.add(.removeImmune, @floatFromInt(q.remove));
                try out.add(.takeAim, 1);
            },
            .overclock => |q| if (village(m, t)) try out.add(.rangeScale, q.village) else try out.add(.rate, q.rate),
            .ultra => |q| if (village(m, t))
                try out.add(.rangeScale, stacked(q.village, g.count))
            else
                try out.add(.rate, stacked(q.rate, g.count)),
            else => {},
        }
    }
}

// OverclockPermanentMutator.Mutate (15e87f0) combines stacks
// additively before applying a single multiplier.
fn stacked(multiplier: f32, count: u32) f32 {
    return 1 + (multiplier - 1) * @as(f32, @floatFromInt(count));
}

test "two Ultraboost stacks shorten a three-second Overclock reload to 99 frames" {
    const Rate = @import("timing.zig").Rate;
    try std.testing.expectEqual(@as(u32, 99), Rate.fromSeconds(3 * @as(f32, 0.6) * stacked(0.96, 2)).period);
    try std.testing.expectApproxEqAbs(@as(f32, 1.15), stacked(1.015, 10), 0.000001);
}
