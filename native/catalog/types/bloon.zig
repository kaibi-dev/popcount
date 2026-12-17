const status = @import("status.zig");
const Layer = model.Layer;
const Vec = track.Vec;
const track = @import("../../core/track.zig");
const model = @import("../model.zig");
const std = @import("std");

pub const Bloon = struct {
    encounter: u32 = model.none,
    landing: u32 = 0,
    gliding: bool = false,
    wave: u32 = 0,
    sky: []@import("sky.zig").Ailments = &.{},
    revealed: bool = false,
    id: u32,
    path: u32,
    layer: u32,
    hp: u32,
    pos: Vec,
    altitude: ?f32 = null,
    distance: f32,
    rotation: f32 = 0,
    axis: Vec = .{ .y = 1 },
    track_speed: f32 = 1,
    invulnerable: bool = false,
    shield_hits: u8 = 0,
    tombstone_frames: u16 = 0,
    revive_as: u32 = model.none,
    revived: bool = false,
    psi: ?@import("heroes.zig").Psi.Hold = null,
    regrow_in: u32 = 0,
    growth_origin: u32 = model.none,
    restored: u32 = 0,
    unpaid: bool = false,
    lost: []const u32 = &.{},
    ancestors: []const u32 = &.{},
    effects: []const status.Active = &.{},
    elapsed: u32 = 0,
    speed: ?f32 = null,
    wind_step: f32 = 0,
    idols: u32 = 0,
    idol_stun: u32 = 0,
    squeeze_until: u32 = 0,
    held_by: u32 = model.none,
    lift: ?Vec = null,
    trance: ?@import("heroes.zig").Trance.Orbit = null,
    knock: ?struct { slot: u32, attack: u32, step: Vec } = null,
    barrage: ?@import("abilities.zig").Barrage.Active = null,
    growth_blocked: bool = false,
    shove_until: u32 = 0,
    shove_owner: i64 = -1,
    shove_factor: f32 = 1,
    zone_scale: f32 = 1,
    zone_blocks_growth: bool = false,
    frozen: bool = false,
    strip: u32 = 0,
    removed: u32 = 0,
    trojan: f32 = 0,
    payout: f32 = 1,
    checked: std.ArrayList(u32) = .empty,
    bonus: u32 = 0,
    cold_bonus: u32 = 0,
    tags: u64 = 0,
    glue: u32 = 0,

    // Zero HP marks a removed slot throughout combat. A resurrected
    // zombie is the exception. Keep its slot live until the next hit but
    // present and debit the actual health left by Bloon.Degrade (12f0160).
    pub fn health(b: *const Bloon) u32 {
        return if (b.revived) 0 else b.hp;
    }

    // Entity.AddBehaviorsOrUpdateModels (12735f0) keeps equal behaviors.
    // Cleansing a shielded layer must not refill spent shield charges.
    // ZombieBloonBehavior.UpdatedModel (137aa40) keeps the original id.
    pub fn changeLayer(b: *Bloon, layers: []const Layer, to: u32, sibling: bool) void {
        const next = &layers[to];
        if (b.encounter != model.none and layers[b.layer].encounter != next.encounter) b.encounter = model.none;
        if (sibling or layers[b.layer].shield_hits != next.shield_hits) b.shield_hits = next.shield_hits;
        if (sibling or b.revive_as == model.none or next.revive_as == model.none) b.revive_as = next.revive_as;
        b.layer = to;
    }

    pub fn tombstone(b: *Bloon, original: u32, frames: u16) void {
        b.layer = original;
        b.tombstone_frames = frames;
        b.invulnerable = true;
        b.speed = 0;
        b.psi = null;
        b.barrage = null;
    }

    pub fn properties(b: *const Bloon, layer: Layer) u32 {
        return (layer.properties | @as(u32, if (b.frozen) 16 else 0)) & ~(b.strip | b.removed);
    }

    pub fn offTrack(b: *const Bloon) bool {
        return b.knock != null or b.squeeze_until != 0 or b.wind_step != 0 or b.held_by != model.none or b.lift != null or
            (b.trance != null and b.trance.?.ended == null);
    }

    pub fn affect(b: *Bloon, path: track.Path, layer: Layer) void {
        if (path.effects.len == 0) return;
        const effect = path.effect(b.distance);
        b.invulnerable = if (layer.moab) effect.moab_immune else effect.immune;
        b.track_speed = effect.speed;
    }

    // All shots in a frame test the same rotated collision circles. Keep
    // the same basis as Vec.rotated, including the f64 trig -> f32 rounding.
    pub fn orient(b: *Bloon, degrees: f32) void {
        if (degrees != b.rotation) b.axis = Vec.forward(degrees);
        b.rotation = degrees;
    }
    pub fn offset(_: *const Bloon, axis: Vec, circle: [3]f32) Vec {
        return @import("projectiles.zig").Seeking.offset(axis, circle);
    }
};

pub const Point = struct {
    ally: i64 = 0,
    pos: Vec,
    rotation: f32,
    height: f32 = 0,
};

pub const Aim = struct {
    id: u32 = 0,
    offset: Vec = .{},
    point: ?Point = null,
};
