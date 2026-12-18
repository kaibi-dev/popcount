const std = @import("std");
const model = @import("../model.zig");

pub const Adjustment = struct {
    tags: u64,
    invert: bool,
    reset: bool,
    prevent: bool,
    speed: f32,
    duration: f32,
    override: u32,
};

pub const Maim = struct { tags: u64, duration: u32 };

pub const Match = struct { names: []const []const u8, present: bool };

pub const Spec = struct {
    kind: enum { SlowModel, SlowOnPopModel, SlowForBloonModel, SlowMinusAbilityDurationModel, FreezeModel, AddBehaviorToBloonModel, AddBehaviorToSingleBloonModel, KnockbackModel, BloonSlapModel, SlowMaimMoabModel, AddTagToBloonModel, AddBonusDamagePerHitToBloonModel, RemoveDamageTypeModifierModel, RemoveBloonTypeModifierModel, ChilledModel },
    no_refresh: bool = false,
    unique: bool = false,
    cascade: bool = false,
    name: []const u8,
    layers: u32,
    frames: u32,
    after: bool,
    glue: u32,
    speed: f32,
    moabs: bool,
    block_growth: bool,
    on_collision: u32 = 0,
    leak_multiplier: f32 = 1,
    haunt: ?@import("heroes.zig").Corvus.Haunt = null,
    hex: f32 = 0,
    adjustments: []const Adjustment,
    filter: model.Filter,
    on_damage: bool,
    dont_copy: bool,
    knockback: ?[3]f32,
    maim: []const Maim,
    bonus: u32,
    cold_bonus: u32 = 0,
    strip: u32,
    tag: u64,
    chance: f64,
    retain: bool,
    stun: bool,
    mark: f32,
    dot: u32 = model.none,
    interval: u32 = 0,
    delay: u32 = 0,
    immediate: bool = false,
    event: enum { none, EmitOnPopModel, EmitOnDestroyModel, CarryProjectileModel, ProjectileOverTimeModel, UnstableConcoctionSplashModel } = .none,
    payload: u32 = model.none,
    unstable: []const u32 = &.{},
    ignore_frame: bool = false,
    self_hit: bool = false,
    emit_on_destroy: bool = false,
    reward: ?[2]f32 = null,
};

pub const Active = struct {
    registration: Registration = .{},
    spec: u32,
    weapon: u32,
    expires: u32,
    layers: u32,
    due: ?u32,
    start: u32,
};

// AddBehaviorToBloonInZone.AddMutator (1007df0) installs an untimed
// priority-one mutator (153a540). Its position matters when copying even
// though it contributes no damage and has no firing weapon.
pub const grow_block = Spec{
    .kind = .AddBehaviorToBloonModel,
    .name = "GrowBlock",
    .layers = 0,
    .frames = model.none,
    .after = false,
    .glue = 0,
    .speed = 1,
    .moabs = false,
    .block_growth = true,
    .adjustments = &.{},
    .filter = .{},
    .on_damage = false,
    .dont_copy = false,
    .knockback = null,
    .maim = &.{},
    .bonus = 0,
    .strip = 0,
    .tag = 0,
    .chance = 0,
    .retain = false,
    .stun = false,
    .mark = 0,
};

// DamageOverTime.Process (1324450) is a separate delegate. A newly
// affected old bloon can run after a younger bloon's effect. Capture the
// boundaries of both creation streams when the delegate joins the list.
pub const Registration = struct {
    order: u64 = 0,
    bloon: u32 = 0,
    shot: u32 = 0,
};

// BadImmunity.FilterMutation (131d2a0) reads the two string lists from
// BloonMutatorData in the build 27219645 game_data_assets_all bundle.
pub fn badRejects(id: []const u8) bool {
    if (std.mem.startsWith(u8, id, "Wind")) return true;
    const tags = [_][]const u8{
        "Slow",                         "Knockback",                "Stun",              "Ice:Regular",       "Ice:Super",               "AbsoluteZero:Regular",
        "Snowstorm:Regular",            "Permafrost",               "ArcticWind",        "PermaEliteFrost",   "Silas:Rime",              "Silas:Regular:Freeze",
        "FrozenCascade:Regular:Freeze", "ObynGreenfoot-Totem-Slow", "VineRuptureSlow",   "LotusTreeStun",     "Freeze:Popseidon:Normal", "IceParagon:MainFreeze",
        "IceParagon:Snowstorm",         "IceParagon:Arctic",        "IceParagon:Frozen", "Permafrost:Normal", "Glue",                    "GlueTrap",
        "leaping_smash_stun",
    };
    for (tags) |tag| if (std.mem.indexOf(u8, id, tag) != null) return true;
    return false;
}
