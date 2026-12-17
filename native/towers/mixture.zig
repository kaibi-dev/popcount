//! Alchemist support is attached to the receiving tower, across all weapons.
//! TargetFriendly.MutatedOrder (11162c0), BrewTargetting.GetTarget (10ed220),
//! Exhausted (fa5f60 / fa81e0) and the shared shot counter (10072e0).
const specs = @import("../catalog/types/mixture.zig");
const track = @import("../core/track.zig");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const Aim = @import("../bloons/bloon.zig").Aim;
const std = @import("std");
const variants = @import("variants.zig");
const Match = @import("../sim/match.zig").Match;
const Tower = @import("../sim/match.zig").Tower;
pub const State = specs.State;
pub const Ally = specs.Ally;

pub fn from(m: *const Match, t: *const Tower) Ally {
    const name = m.data().shop[t.shop].name;
    return .{ .owner = t.id, .pos = t.pos, .height = t.terrain.height, .shop = t.shop, .armed = m.profile(t).weapons.len > 0 and !(std.mem.eql(u8, name, "MonkeyVillage") and t.tiers[2] >= 5), .accepts_acid = !std.mem.eql(u8, name, "GlueGunner") or t.tiers[0] >= 2 };
}

pub fn find(world: *World, owner: i64) ?*State {
    for (world.data.allies) |*ally| if (ally.owner == owner) return &ally.state;
    return null;
}

pub const Recipe = specs.Recipe;

fn apply(self: Recipe, effects: *variants.Effects) !void {
    if (self.acid) {
        try effects.add(.removeImmune, 1);
        for (self.modifiers) |*mod| try effects.append(.{ .kind = .acidicMixture, .value = 0, .modifier = mod });
    } else {
        try effects.add(.damage, self.damage);
        try effects.add(.pierce, self.pierce);
        try effects.add(.brewRange, self.range);
        try effects.add(.brewRate, self.rate);
    }
}

pub fn select(self: Recipe, world: *World, w: model.Weapon, reach: f32) ?Aim {
    var best: ?Aim = null;
    var limit: f32 = if (self.acid) 30000 else reach * reach;
    for (world.data.allies) |ally| {
        // GetTargets orders the full sequence before applying its filters.
        const roll = if (self.acid) @trunc(world.rng.double() * 10000) else 0;
        if (!self.eligible(ally)) continue;
        const state = ally.state;
        if (self.acid) {
            if (state.acid > 0 and (state.acid_source != 0) != self.permanent) continue;
        } else if (state.brew > 0 or state.block > 0) continue;
        const d = ally.pos.sub(w.pos).len2();
        // BrewTargetting.GetTarget (10ed220) uses GetClosestTowerInRange
        // (e20a30). Its inclusive distance replaces even an equal best.
        // TargetFriendly instead keeps the first equal random key.
        if (self.acid and d >= reach * reach) continue;
        const score: f32 = if (self.acid) @floatCast(roll + @as(f64, if (state.acid > 0) 20000 else 0)) else d;
        if (score > limit or (self.acid and score == limit)) continue;
        const origin = track.Vec{ .x = w.pos.x, .y = if (world.cached) w.pos.y - 10 / track.camera else w.pos.y };
        best = .{ .point = .{ .pos = ally.pos, .height = ally.height, .ally = ally.owner, .rotation = ally.pos.sub(origin).rotation() } };
        limit = score;
    }
    return best;
}

// Retain the recipes for timed coatings that outlive a sold alchemist.
// The pointers refer only to immutable catalog attacks.
pub const Recipes = struct {
    items: [3]?*const Recipe = @splat(null),

    pub fn remember(self: *Recipes, r: *const Recipe) void {
        self.items[if (r.acid) 0 else @min(r.level, 2)] = r;
    }
    pub fn active(self: Recipes) bool {
        for (self.items) |p| if (p != null) return true;
        return false;
    }
    pub fn bind(self: Recipes, m: *Match, t: *const Tower, ally: Ally, slot: u32, id: u32, normal: u32, change: variants.Change, effects: *variants.Effects) !?[9]u32 {
        var ids: [9]u32 = @splat(normal);
        const p = m.profile(t);
        var any = false;
        const before = effects.count;
        defer effects.count = before;
        const limit: usize = if (ally.pool.ammo == 0) 6 else 9;
        for (1..limit) |index| {
            effects.count = before;
            const mask = if (index < 6) index else (index - 6) * 2;
            if (index >= 6) try effects.add(.removeImmune, 1);
            if (mask & 1 != 0) {
                const acid = self.items[0] orelse continue;
                if (!acid.eligible(ally)) continue;
                try apply(acid.*, effects);
            }
            var resolved = change;
            if (mask >= 2) {
                const brew = self.items[mask >> 1] orelse continue;
                if (!brew.eligible(ally)) continue;
                try apply(brew.*, effects);
                for (p.support.links) |q| {
                    if (q.slot != slot) continue;
                    const radius = t.range + p.range * brew.range + q.offset;
                    if (q.paired) resolved.paired_radius = radius else resolved.radius = radius;
                }
            }
            ids[index] = try m.bank.derive(m.storage.allocator(), m.data().setup.attacks, id, resolved, effects.slice());
            any = true;
        }
        return if (any) ids else null;
    }

    pub fn range(self: Recipes, w: *const World, t: *const Tower, original: f32) f32 {
        for (w.data.allies) |ally| {
            if (ally.owner != t.id or ally.state.level == 0) continue;
            if (self.items[@min(2, ally.state.level)]) |r| return t.range + original * r.range;
        }
        return t.range;
    }
};
