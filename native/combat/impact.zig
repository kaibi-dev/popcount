//! Contact behaviors that run before Damage.Collide.
const specs = @import("../catalog/types/impact.zig");
const bloon = @import("../bloons/bloon.zig");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const Bloon = bloon.Bloon;
const status = @import("../bloons/status.zig");

pub const Cost = specs.Cost;
pub const Refund = specs.Refund;
pub const Cash = specs.Cash;
pub const Health = specs.Health;
pub const Cleanse = specs.Cleanse;

pub fn apply(self: *const Cleanse, world: *World, b: *Bloon, slot: u32, damaging: bool) !bool {
    const layer = world.data.layers[b.layer];
    if (self.damage and !damaging or (self.exclude & layer.tags) != 0 or self.require & layer.tags != self.require) return false;
    const replacement = self.layers[b.layer];
    if (replacement != b.layer) {
        if (replacement == model.none) return error.MissingCleansedLayer;
        const base = world.data.layers[replacement];
        const before = layer.below + b.hp;
        if (layer.hp != base.hp) {
            const fraction = @as(f32, @floatFromInt(b.hp)) / @as(f32, @floatFromInt(layer.hp));
            const hp: u32 = @intFromFloat(fraction * @as(f32, @floatFromInt(base.hp)));
            b.hp = hp;
        }
        b.changeLayer(world.data.layers, replacement, false);
        // RemoveBloonModifiers.Collide (ffb6a0) compares current
        // effective health, including descendants (1307520). Both
        // totals are converted to single precision before subtraction.
        if (layer.fortified and !base.fortified and !world.data.weapons[slot].sold) {
            const credit = @as(f32, @floatFromInt(before)) - @as(f32, @floatFromInt(base.below + b.hp));
            if (credit > 0) world.cycles[slot].damage += @intFromFloat(credit);
        }
        if (base.grow_frames == 0) {
            b.lost = &.{};
            b.regrow_in = 0;
        } else if (b.lost.len > 0) {
            const names = try world.alloc.alloc(u32, b.lost.len);
            for (names, b.lost) |*next, prev| {
                next.* = self.layers[prev];
                if (next.* == model.none) return error.MissingCleansedLayer;
            }
            b.lost = names;
        }
        if (b.effects.len > 0) status.refresh(b, world);
    }
    return layer.tags & self.lead != 0;
}

pub const Scale = specs.Scale;
pub const Push = specs.Push;
pub const Wind = specs.Wind;

pub fn move(world: *const World, b: *Bloon, radius: f32, distance: f32) void {
    const path = world.data.paths[b.path];
    bloon.pushBack(b, world, distance, path.spawn - 1.25 * radius);
}

pub fn displace(world: *World, b: *Bloon, a: *const model.Attack, damaging: bool) !void {
    const layer = world.data.layers[b.layer];
    if (a.get(.push)) |push| {
        if ((!push.damage or damaging) and (push.tag == 0 or push.tag & layer.tags != 0) and !layer.bad) {
            var scale: f32 = 1;
            for (push.scales) |item| {
                if (layer.tags & item.tag == 0) continue;
                scale = item.factor;
                break;
            }
            move(world, b, layer.radius, push.distance * scale);
        }
    }
    for (a.value(.winds)) |wind| try blow(world, b, wind);
}

pub fn blow(world: *World, b: *Bloon, wind: Wind) !void {
    const layer = world.data.layers[b.layer];
    if (!bloon.canPush(b, world, layer) or layer.moab and !wind.moab) return;
    if (wind.match != 0 and (wind.match & layer.tags == 0) == wind.inclusive) return;
    if (world.rng.double() > wind.chance) return;
    if (status.has(b, world, "Knockback")) try status.clear(world, b, &.{"Knockback"});
    // BuffBlowbackZoneModel.Mutator (156b2e0) multiplies both bounds.
    const low = wind.low * world.blowback;
    var distance = low + world.rng.single() * (wind.high * world.blowback - low);
    if (wind.tags & layer.tags != 0) distance *= wind.scale;
    b.altitude = @import("../bloons/geometry.zig").height(b, world);
    move(world, b, layer.radius, distance);
    b.wind_step = if (wind.constant != 0) wind.constant else layer.step * wind.speed;
}
