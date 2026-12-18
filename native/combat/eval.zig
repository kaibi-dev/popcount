//! Evaluate catalog filters and damage modifiers against live combat state.
const std = @import("std");
const model = @import("../catalog/model.zig");
const Filter = model.Filter;
const Modifier = model.Modifier;
const Attack = model.Attack;
const Layer = model.Layer;
const status = @import("../bloons/status.zig");
const Bloon = @import("../bloons/bloon.zig").Bloon;
const World = @import("../sim/world.zig").World;

pub fn allows(self: Filter, layer: Layer, b: *const Bloon, world: *const World) bool {
    if (self.on_screen) |include_radius| {
        const margin = if (include_radius) layer.radius else 0;
        if (@abs(b.pos.x) > 150 + margin or @abs(b.pos.y) > 116 + margin) return false;
    }
    if (!self.matches(&layer, b.layer, layer.tags | b.tags, b.properties(layer))) return false;
    if (self.glue > 0 and b.glue >= self.glue or self.on_track and b.offTrack()) return false;
    for (self.states) |rule| {
        for (rule.names) |name| if (status.has(b, world, name) != rule.present) return false;
    }
    return true;
}

const Hit = struct { b: *const Bloon, world: *World, bounced: bool };

fn applies(self: Modifier, layer: *const Layer, index: u32, hit: ?Hit) bool {
    if (self.retarget and (hit == null or !hit.?.bounced)) return false;
    if (self.states.len > 0) {
        const context = hit orelse return false;
        var ok = self.all_states;
        for (self.states) |key| {
            if (status.hasKey(context.b, context.world, key) != self.all_states) {
                ok = !self.all_states;
                break;
            }
        }
        if (!ok) return false;
        if (self.no_tags) return true;
    }
    if (self.by_id.len != 0 and std.mem.findScalar(u32, self.by_id, index) != null) return true;
    if (self.exact) return false;
    const matched = if (self.every) self.tags & layer.tags == self.tags else self.tags & layer.tags != 0;
    return matched != self.invert;
}

pub fn damageAgainst(self: *const Attack, b: *const Bloon, world: *World) u32 {
    return damageAt(self, b, world, self.damage, 0, null, false);
}

pub fn damageAt(self: *const Attack, b: *const Bloon, world: *World, base: u32, age: u32, start: ?f32, bounced: bool) u32 {
    const layer = &world.data.layers[b.layer];
    const hit = Hit{ .b = b, .world = world, .bounced = bounced };
    if (b.encounter != model.none and !b.revealed) {
        const tag = world.boss.actor(b).portal.camo_tag;
        if (tag != 0) {
            var active = layer.*;
            active.tags |= tag;
            return damageFor(self, &active, b.layer, hit, base, age, start);
        }
    }
    return damageFor(self, layer, b.layer, hit, base, age, start);
}

pub fn directDamage(self: *const Attack, layer: *const Layer, index: u32) u32 {
    return damageFor(self, layer, index, null, self.damage, 0, null);
}

fn damageFor(self: *const Attack, layer: *const Layer, index: u32, hit: ?Hit, base: u32, age: u32, start: ?f32) u32 {
    if (self.remainder == 0 and self.modifiers.len == 0 and self.cap <= 0 and !self.has(.damage_growth) and self.value(.cash_scale).len == 0 and self.value(.per_shield) == 0 and !self.has(.below_life) and !self.has(.wrath) and !self.has(.primordial) and !self.has(.affliction)) return base;
    var before: f32 = self.remainder;
    var after: f32 = 0;
    var factor: f32 = 1;
    for (self.modifiers) |m| {
        if (!applies(m, layer, index, hit)) continue;
        if (m.uncapped) after += m.add else before += m.add;
        if (!self.ignore_multipliers) factor *= m.multiplier;
    }
    if (hit) |context| {
        const world = context.world;
        if (!self.ignore_multipliers) {
            // GetDamageMultiplier (fd9eb0, fd9d20).
            if (self.value(.per_shield) != 0) factor *= 1 + @as(f32, @floatCast(world.shield)) * self.value(.per_shield);
            if (self.get(.below_life)) |q| factor *= 1 + @max(0, q[0] - @as(f32, @floatCast(world.lives))) * q[1];
        }
        if (self.get(.affliction)) |q| before += @import("../towers/abilities/blades.zig").bonus(q, world, context.b);
        // DamageModifierPrimordialWrath.GetDamageMultiplier (fdb340).
        if (self.get(.primordial)) |buff| if (self.value(.primordial_active) and !self.ignore_multipliers and buff[0] > 0) {
            factor *= std.math.clamp(1 + @trunc(world.totalRbe() / buff[0]) * buff[1], 1, buff[2]);
        };
        if (self.get(.wrath)) |buff| before += std.math.clamp(world.totalRbe() / buff[0] * buff[1], 0, buff[2]);
        if (self.get(.damage_growth)) |g| {
            // ScaleDamageWithTime.GetDamageMultiplier (fff710) includes
            // both the emission tick and the current simulation tick.
            if (!self.ignore_multipliers) factor *= @min(g[1], @max(1, (start orelse g[0]) + (@as(f32, @floatFromInt(age +| 1)) * g[2]) / 60));
        }
        for (self.value(.cash_scale)) |entry| {
            if (world.cash < entry.threshold) continue;
            for (entry.modifiers) |m| {
                before += m.add;
                if (!self.ignore_multipliers) factor *= m.multiplier;
            }
            break;
        }
    }
    var result = model.roundEven((@as(f32, @floatFromInt(base)) + before) * factor);
    if (self.cap > 0) result = @min(result, self.cap);
    return @intFromFloat(@min(2_000_000_000, @max(0, result + model.roundEven(after * factor))));
}
