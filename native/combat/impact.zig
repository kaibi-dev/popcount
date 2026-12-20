//! Contact behaviors and displacement on projectile impact.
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

pub fn displace(world: *World, b: *Bloon, a: *const model.Attack, damaging: bool) void {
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
}

pub fn blow(world: *World, b: *Bloon, wind: Wind) !void {
    try blowGroup(world, b, &.{}, wind);
}

pub fn blowGroup(world: *World, b: *Bloon, children: []Bloon, wind: Wind) !void {
    const layer = world.data.layers[b.layer];
    if (!bloon.canPush(b, world, layer) or layer.moab and !wind.moab) return;
    if (!status.pastEntrance(&world.data.paths[b.path], world.caches[b.path], b.distance)) return;
    if (windExcludes(wind.match, wind.inclusive, layer.tags)) return;
    if (world.rng.double() > wind.chance) return;
    try attachWind(world, b, wind);
    // SpawnChildren.CreatedChildren (1362320) copies the mutator after
    // spacing siblings. Each attachment rolls its own travel distance.
    for (children) |*child| try attachWind(world, child, wind);
}

// Wind.Collide (101ddd0) stops on HasTag == tagInclusive, then
// rejects when the loop result equals the same flag.
fn windExcludes(filter: u64, inclusive: bool, tags: u64) bool {
    if (filter == 0) return false;
    const matching = filter & tags;
    return if (inclusive) matching != 0 else matching == filter;
}

test "wind rejects any inclusive tag or every exclusive tag before rolling" {
    const std = @import("std");
    try std.testing.expect(!windExcludes(0, false, 3));
    try std.testing.expect(!windExcludes(3, true, 4));
    try std.testing.expect(windExcludes(3, true, 1));
    try std.testing.expect(!windExcludes(3, false, 1));
    try std.testing.expect(windExcludes(3, false, 7));
}

pub fn attachWind(world: *World, b: *Bloon, wind: Wind) !void {
    const layer = world.data.layers[b.layer];
    if (status.has(b, world, "Knockback")) try status.clear(world, b, &.{"Knockback"});
    // BuffBlowbackZoneModel.Mutator (156b2e0) multiplies both bounds.
    const low = wind.low * world.blowback;
    const high = wind.high * world.blowback;
    // MoveWithWind.Attatched (135a3e0) treats an unbounded maximum
    // as the current distance before sampling the displacement.
    var distance = low + world.rng.single() * ((if (high > 99999) b.distance else high) - low);
    if (wind.tags & layer.tags != 0) distance *= wind.scale;
    b.altitude = @import("../bloons/geometry.zig").height(b, world);
    move(world, b, layer.radius, distance);
    // MoveWithWind.Attatched (135a3e0) changes distance now. Its
    // process delegate joins the next pass, after the bloon's Grow.
    status.replaceRoundClone(b, world);
    b.wind_step = if (wind.constant != 0) wind.constant else layer.step * wind.speed;
    if (world.forests.len != 0) try @import("../towers/forest.zig").insert(world, b.id, model.none);
    try world.process_list.winds.put(world.alloc, b.id, wind);
    try world.process_list.register(.{ .wind = b.id });
}

// MoveWithWind.Process (135a620) reads speedFrames from the current
// layer, including a regrowth or split since the wind was attached.
pub fn advanceWind(world: *World, b: *Bloon, wind: Wind) bool {
    if (b.hp == 0 or b.wind_step == 0) return false;
    const speed = if (wind.constant != 0) wind.constant else bloon.speedFrames(b, world.data.layers[b.layer]) * wind.speed;
    if (speed == 0) return true;
    b.wind_step = speed;
    const target = world.data.paths[b.path].point(world.caches[b.path], b.distance);
    if (!bloon.approach(b, world, target, @import("../bloons/geometry.zig").trackHeight(b, world), b.wind_step, true)) return true;
    b.wind_step = 0;
    return false;
}
