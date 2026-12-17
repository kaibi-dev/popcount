//! Immutable, indexed model inputs and initial round state.
//! Names and the model graph are resolved by the offline asset compiler.
const std = @import("std");
const track = @import("../core/track.zig");
const Vec = track.Vec;
const flight = @import("../combat/flight.zig");
const status = @import("../bloons/status.zig");
const impact = @import("../combat/impact.zig");
const supply = @import("../towers/supply.zig");
const Bloon = @import("../bloons/bloon.zig").Bloon;
const World = @import("../sim/world.zig").World;

pub const none = std.math.maxInt(u32);
pub const max_entities = 65536;
pub const max_frames = 1_000_000;
// SuperMonkeyBeacon-200 and -300 mark a single discharge with this
// explicit cooldown (WeaponModel records 231004 and 231006).
pub fn validRate(rate: f32) bool {
    return (rate >= 0 and rate <= 1_000_000) or rate == 9_999_999;
}

pub const Spawn = struct {
    frame: u32,
    layer: u32,
    path: u32,
    hp: u32,
};

pub const Layer = struct {
    is_boss: bool = false,
    encounter: u32 = none,
    fortified: bool = false,
    number: u32 = 0,
    lead: bool = false,
    rock: bool = false,
    vigilante_exempt: bool = false,
    unpullable: bool = false,
    unliftable: bool = false,
    total_cash: f32 = 0,
    total_layers: u32 = 1,
    kind: @import("../towers/sentry.zig").Kind = .other,
    hp: u32,
    step: f32,
    speed: f32,
    radius: f32,
    danger: f32,
    cash: f32,
    leak: f32,
    properties: u32,
    camo: bool,
    moab: bool,
    distribute: bool,
    children: []const u32 = &.{},
    grow_to: u32 = none,
    override_child: ?@import("../towers/sentry.zig").Kind = null,
    grow_frames: u32 = 0,
    shield_hits: u8 = 0,
    revive_frames: u16 = 0,
    revive_as: u32 = none,
    circles: []const [3]f32 = &.{},
    collision_axis: u32 = none,
    extent: f32 = 0,
    tags: u64 = 0,
    slow_immune: bool = false,
    heavy: bool = false,
    bad: bool = false,
    stun_scale: f32 = 1,
    below: u64 = 0,
    morphable: bool = false,
    vine_bonus: f32 = 0,

    pub fn heightOffset(self: *const Layer) f32 {
        return if (self.is_boss) 180 else if (self.moab) 120 else 20;
    }
};

pub const Filter = struct {
    chance: ?f32 = null,
    exclude: u64 = 0,
    mib: u64 = 0,
    take_aim: u64 = 0,
    hit_black: u64 = 0,
    exclude_layers: []const u32 = &.{},
    require: []const u64 = &.{},
    properties: u32 = 0,
    moab: ?bool = null,
    camo: bool = false,
    cone: f32 = 0,
    inside: bool = true,
    sector: ?[2]f32 = null,
    relative: bool = false,
    states: []const status.Match = &.{},
    glue: u32 = 0,
    on_track: bool = false,
    on_screen: ?bool = null,

    pub fn matches(self: Filter, layer: *const Layer, index: u32, tags: u64, properties: u32) bool {
        if (self.camo and !layer.camo or self.exclude & tags != 0 or self.properties & properties != 0) return false;
        if (std.mem.findScalar(u32, self.exclude_layers, index) != null) return false;
        if (self.moab) |moab| if (moab != layer.moab) return false;
        for (self.require) |required| if (required & layer.tags == 0) return false;
        return true;
    }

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
};

const Hit = struct { b: *const Bloon, world: *World, bounced: bool };

pub const Modifier = struct {
    tags: u64,
    every: bool,
    invert: bool,
    multiplier: f32,
    add: f32,
    uncapped: bool,
    by_id: []const u32 = &.{},
    exact: bool = false,
    states: []const []const u8 = &.{},
    all_states: bool = false,
    no_tags: bool = false,
    retarget: bool = false,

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
};

pub const Target = enum { First, Last, Close, Strong, Elite, Submerge, Normal, Locked, TargetIndependant, TargetSelectedPoint, Track, CloseTrack, SmartTrack, AutoTrack, Circle, FigureEight, FigureInfinite, Centered, FollowTouch, PatrolPoints, LockInPlace, Pursuit, DivideAndConquer, ZoneDefense, SniperParagonElite, Wingmonkey };
pub const Provider = struct {
    base: u64 = 0,
    owner: i64,
    pos: Vec,
    height: f32,
    reach: f32,
    camo: bool,
    through: bool,
    supplies: bool,
};
pub const Zone = struct {
    until: u32 = none,
    camo_block: bool = false,
    air: u32 = none,
    pos: Vec,
    radius: f32,
    group: u64,
    exclude: u64,
    include: u64,
    invisible: bool,
    scale: f32,
    grow: bool,
};
pub const Trigger = struct {
    kind: enum {
        contact,
        damage,
        exhaust_pierce,
        exhaust_fraction,
        expire,
        blocker,
        interval,
        grow,
        scatter,
        cluster,
        scatter_exhaust,
    },
    minimum: u32 = 0,
    child: u32,
    at_bloon: bool,
    pass_hits: bool,
    every: u32,
    count: u32,
    cooldown: u32,
    rotation: bool,
    direct_contact: bool = false,
    rail_split: ?@import("../towers/magus.zig").Split = null,
    pierce_fraction: f32,
    duration_fraction: f32,
    target_position: bool,
    growth: ?[3]f32 = null,
    track_range: f32 = 0,
    search_range: f32 = 0,
    scatter_radius: f32 = 0,
    collide_target: bool = false,
    destroy: bool = false,
};

pub const Spread = struct {
    plain: bool = false,
    arc: bool,
    angle: f32,
    start: f32,
    jitter: ?f32,
    offset: f32,
    eject: f32,
    speed: ?[2]f32,
};
pub const Carry = struct {
    targets: u64,
    colliders: u64,
    damage: u32,
    step: f32,
    reverse: bool,
};

pub const InstantPosition = struct { fixed: bool, expire: bool, ignore_z: bool };

pub const Attack = struct {
    attack_name: []const u8 = "",
    weapon_name: []const u8 = "",
    projectile_name: []const u8 = "",
    orbit_display: ?@import("../towers/orbit.zig").Config = null,
    chip_map: bool = false,
    arc_emission: bool = false,
    aim_at_bloon: bool = false,
    use_air_rotation: bool = false,
    remainder: f32 = 0,
    mana: ?u32 = null,
    sky: []const @import("../towers/sky.zig").Rule = &.{},
    burst_angles: []const f32 = &.{},
    fixed_range: bool = false,
    lifespan: f32 = 0,
    carry: ?Carry = null,
    rail_bound: bool = false,
    affliction: ?@import("../towers/abilities/blades.zig").Affliction = null,
    clear_on_exit: bool = false,
    knockback_bonus: u32 = 0,
    angle: f32 = 0,
    undead: ?@import("../towers/necro.zig").Wave = null,
    levels: []const u32 = &.{},
    trance: ?@import("../towers/heroes/trance.zig").Rule = null,
    keep_empty: bool = false,
    pause_others: u32 = 0,
    falcon: ?@import("../towers/falcon.zig").Rules = null,
    shark: ?@import("../towers/shark.zig").Rules = null,
    shark_launcher: bool = false,
    ward: ?@import("../towers/abilities/ward.zig").Spec = null,
    trap: ?@import("../towers/trap.zig").Rules = null,
    sentries: []const @import("../towers/sentry.zig").Design = &.{},
    deployment: ?@import("../towers/deployment.zig").Layout = null,
    mixture: ?@import("../towers/mixture.zig").Recipe = null,
    capture: ?@import("../towers/scrapper.zig").Capture = null,
    scrap: ?@import("../towers/scrapper.zig").Scrap = null,
    airborne: bool = false,
    continuous: bool = false,
    over_track: bool = false,
    delayed: ?[3]u32 = null,
    line: ?@import("../combat/line.zig").Line = null,
    moab_damage: ?u32 = null,
    supply: ?@import("../towers/supply.zig").Rules = null,
    turn: f32 = 0,
    aim_height: f32 = 0,
    rate: f32 = 0,
    rules: ?@import("../towers/timing.zig").Rules = null,
    shared: bool = false,
    emitters: ?u64 = null,
    cold: bool = false,
    freeze_scale: f32 = 1,
    detonate: f32 = 0,
    rime: ?@import("../towers/frost.zig").Rime = null,
    frost_tracking: ?@import("../towers/frost.zig").Tracking = null,
    share_sight: bool = false,
    submerged: ?bool = null,
    enables: u32 = 0,
    requires: u32 = 0,
    view: f32 = 0,
    view_offset: f32 = 0,
    view_refresh: u32 = 0,
    step: f32,
    lifetime: u32,
    damage: u32,
    pierce: f32,
    max_pierce: f32 = 0,
    radius: f32,
    period: u32,
    animation: i32 = 0,
    eject: [3]f32 = .{ 0, 0, 0 },
    check_eject: bool = false,
    minimum: f32 = 0,
    reach: f32,
    global: bool = false,
    camo: bool,
    sees_camo: bool,
    immune: u32 = 0,
    pass_immune: bool = false,
    distribute: bool = true,
    through: bool = false,
    ignore_blockers: bool = false,
    collision_sight: bool = false,
    blocker: f32 = 0,
    pierce_point: bool = false,
    instant: bool = false,
    rotates: bool = true,
    count: u32 = 1,
    offset: f32 = 0,
    rotation_offset: f32 = 0,
    arc_step: f32 = 0,
    projectile_fan: ?[2]f32 = null,
    missed_rate: f32 = 0,
    cap: f32 = 0,
    ignore_multipliers: bool = false,
    modifiers: []const Modifier = &.{},
    filter: Filter = .{},
    collision: Filter = .{},
    force_carry: u64 = 0,
    override_distribution: bool = false,
    burst: u32 = 1,
    interval: u32 = 0,
    mount: f32 = 0,
    bearing: f32 = 0,
    post_bearing: ?f32 = null,
    markers: []const [3]f32 = &.{},
    spread_markers: bool = false,
    inherit_camo: bool = false,
    parallel: ?[3]f32 = null,
    at_target: bool = false,
    instant_position: ?InstantPosition = null,
    follow_target: bool = false,
    only_target: bool = false,
    collidable: bool = true,
    clear: u32 = 0,
    refresh: u32 = 0,
    persist: u32 = 0,
    absolute_age: bool = false,
    hold: u32 = 0,
    trojan: f32 = 0,
    random_rate: u32 = 0,
    triggers: []const Trigger = &.{},
    effects: []const u32 = &.{},
    remove: []const []const u8 = &.{},
    other: u32 = none,
    duplicates: ?@import("../towers/air/jet.zig").Duplicate = null,
    alternates: []const @import("../towers/timing.zig").Alternate = &.{},
    alternate: u32 = none,
    bonus_projectile: ?@import("../towers/abilities/heat.zig").Bonus = null,
    heat_buff: ?@import("../towers/abilities/heat.zig").Buff = null,
    swap_every: u32 = 0,
    paired: u32 = none,
    spread: ?Spread = null,
    random_age: ?[2]u32 = null,
    random_range: ?[3]f32 = null,
    random_angle: f32 = 0,
    rotation_cone: f32 = 0,
    random_rotation: bool = false,
    dispersion: ?f32 = null,
    seek: ?flight.Seek = null,
    arrival: ?flight.Arrival = null,
    bounce: ?flight.Bounce = null,
    first_strike: bool = false,
    focus_rate: f32 = 1,
    magus: @import("../towers/magus.zig").Gate = .any,
    mana_change: i32 = 0,
    zombie: ?@import("../towers/magus.zig").Zombie = null,
    curve: ?flight.Curve = null,
    acceleration: ?[4]f32 = null,
    deceleration: ?[4]f32 = null,
    curvy: ?[2]f32 = null,
    screen_edge: bool = false,
    border: ?bool = null,
    missile: ?@import("../combat/missile.zig").Spec = null,
    contact_delay: u32 = 0,
    collision_interval: u32 = 0,
    cleanses: []const impact.Cleanse = &.{},
    costs: []const impact.Cost = &.{},
    refund: ?impact.Refund = null,
    winds: []const impact.Wind = &.{},
    push: ?impact.Push = null,
    health: ?impact.Health = null,
    cash_scale: []const impact.Cash = &.{},
    inner_ring: f32 = 0,
    size_growth: ?[3]f32 = null,
    damage_growth: ?[3]f32 = null,
    tornado: bool = false,
    per_shield: f32 = 0,
    below_life: ?[2]f32 = null,
    shield_on_pop: ?[2]u32 = null,
    wrath: ?[3]f32 = null,
    primordial: ?[4]f32 = null,
    primordial_active: bool = false,
    spin: f32 = 0,
    knock_speed: f32 = 0,
    knock_exclude: u64 = 0,
    lightning: ?@import("../combat/lightning.zig").Rule = null,
    morph: u32 = none,
    bound: ?bool = null,
    vine: ?u32 = null,
    multi_instant: u32 = 0,
    elite: ?f32 = null,
    zero_rotation: bool = false,
    closest_marker: bool = false,
    psi: ?@import("../towers/heroes/psi.zig").Spec = null,
    preference: []const u64 = &.{},
    mine_delay: u32 = 0,
    seeking_mine: bool = false,
    rebound: ?bool = null,
    fall: ?flight.Fall = null,
    pool_every: u32 = 0,
    pool: ?flight.Pool = null,
    owner_required: bool = false,

    // Non-colliding wrappers move on their own Instant.Process turn.
    // Direct hits, preemptive shots and ground targets have separate clocks.
    pub fn instantWrapper(self: *const Attack) ?InstantPosition {
        if (!self.at_target or self.collidable or self.instant or self.follow_target or
            self.arrival != null or self.supply != null or self.dispersion != null) return null;
        return self.instant_position;
    }

    pub fn cost(self: *const Attack, layer: Layer, required: bool) f32 {
        var extra: u32 = 1;
        for (self.costs) |entry| {
            if (required and entry.exhaust) continue;
            if (entry.tags == 0 or layer.tags & entry.tags != 0) {
                extra = if (required) @max(extra, 1 +| entry.amount) else extra +| entry.amount;
            }
        }
        return @floatFromInt(extra);
    }

    pub fn scale(self: *const Attack, age: u32, start: ?f32) f32 {
        const growth = self.size_growth orelse return 1;
        return @min(growth[1], (start orelse growth[0]) + (@as(f32, @floatFromInt(age)) / 60) * growth[2]);
    }

    pub fn duration(self: *const Attack, stream: *@import("../core/random.zig").Stream) u32 {
        if (self.random_age) |age| return stream.between(age[0], age[1]);
        if (self.random_range) |span| {
            const d = @as(f64, span[0]) + @as(f64, span[1] - span[0]) * stream.double();
            return @max(1, @as(u32, @intFromFloat(d / span[2] * 60 + 0.5)));
        }
        return self.lifetime;
    }

    pub fn damageAgainst(self: *const Attack, b: *const Bloon, world: *World) u32 {
        return self.damageAt(b, world, self.damage, 0, null, false);
    }

    pub fn damageAt(self: *const Attack, b: *const Bloon, world: *World, base: u32, age: u32, start: ?f32, bounced: bool) u32 {
        return self.damageFor(&world.data.layers[b.layer], b.layer, .{ .b = b, .world = world, .bounced = bounced }, base, age, start);
    }

    pub fn directDamage(self: *const Attack, layer: *const Layer, index: u32) u32 {
        return self.damageFor(layer, index, null, self.damage, 0, null);
    }

    fn damageFor(self: *const Attack, layer: *const Layer, index: u32, hit: ?Hit, base: u32, age: u32, start: ?f32) u32 {
        if (self.remainder == 0 and self.modifiers.len == 0 and self.cap <= 0 and self.damage_growth == null and self.cash_scale.len == 0 and self.per_shield == 0 and self.below_life == null and self.wrath == null and self.primordial == null and self.affliction == null) return base;
        var before: f32 = self.remainder;
        var after: f32 = 0;
        var factor: f32 = 1;
        for (self.modifiers) |m| {
            if (!m.applies(layer, index, hit)) continue;
            if (m.uncapped) after += m.add else before += m.add;
            if (!self.ignore_multipliers) factor *= m.multiplier;
        }
        if (hit) |context| {
            const world = context.world;
            if (!self.ignore_multipliers) {
                // GetDamageMultiplier (fd9eb0, fd9d20).
                if (self.per_shield != 0) factor *= 1 + @as(f32, @floatCast(world.shield)) * self.per_shield;
                if (self.below_life) |q| factor *= 1 + @max(0, q[0] - @as(f32, @floatCast(world.lives))) * q[1];
            }
            if (self.affliction) |q| before += q.bonus(world, context.b);
            // DamageModifierPrimordialWrath.GetDamageMultiplier (fdb340).
            if (self.primordial) |buff| if (self.primordial_active and !self.ignore_multipliers and buff[0] > 0) {
                factor *= std.math.clamp(1 + @trunc(world.totalRbe() / buff[0]) * buff[1], 1, buff[2]);
            };
            if (self.wrath) |buff| before += std.math.clamp(world.totalRbe() / buff[0] * buff[1], 0, buff[2]);
            if (self.damage_growth) |g| {
                // ScaleDamageWithTime.GetDamageMultiplier (fff710) includes
                // both the emission tick and the current simulation tick.
                if (!self.ignore_multipliers) factor *= @min(g[1], @max(1, (start orelse g[0]) + (@as(f32, @floatFromInt(age +| 1)) * g[2]) / 60));
            }
            for (self.cash_scale) |entry| {
                if (world.cash < entry.threshold) continue;
                for (entry.modifiers) |m| {
                    before += m.add;
                    if (!self.ignore_multipliers) factor *= m.multiplier;
                }
                break;
            }
        }
        var result = roundEven((@as(f32, @floatFromInt(base)) + before) * factor);
        if (self.cap > 0) result = @min(result, self.cap);
        return @intFromFloat(@min(2_000_000_000, @max(0, result + roundEven(after * factor))));
    }
};

pub fn roundEven(value: f32) f32 {
    const lo = @floor(value);
    if (value - lo != 0.5) return @round(value);
    return if (@mod(lo, 2) == 0) lo else lo + 1;
}

pub const Weapon = struct {
    category: u32 = 0,
    stream: bool = false,
    fragments: []const @import("../towers/frost.zig").Fragments = &.{},
    fragment_tier: u32 = 0,
    fragment_start: u32 = 0,
    sky: ?@import("../towers/sky.zig").Config = null,
    zap: ?@import("../towers/sky.zig").Zap = null,
    slot: u32 = 0,
    generation: u32 = 0,
    guidance: u32 = 0,
    grave: u32 = none,
    nest: ?@import("../towers/falcon.zig").Nest = null,
    drag: ?@import("../towers/shark.zig").Drag = null,
    limited_until: u32 = 0,
    sites: []const @import("../bloons/bloon.zig").Point = &.{},
    next_site: u32 = 0,
    owner: i64,
    recipient: u32 = none,
    variants: ?[9]u32 = null,
    activation: ?@import("../towers/abilities/ability.zig").Trigger = null,
    muted_until: u32 = 0,
    air: u32 = none,
    scrapper: u32 = none,
    delayed: ?@import("../towers/air/air.zig").Burst = null,
    sold: bool = false,
    momentum: u32 = none,
    controller: bool = false,
    shove: ?@import("../towers/air/comanche.zig").Shove = null,
    detects: bool = false,
    control: u32 = none,
    dispenser: supply.State = .{},
    beam: @import("../combat/line.zig").State = .{},
    marks: bool = false,
    prefer_marked: bool = false,
    follow_cursor: bool = false,
    not_before: u32 = 0,
    supplier: i64 = -1,
    orbit: ?@import("../towers/subtower.zig").Orbit = null,
    ammo: u32 = 0,
    peels: u32 = 0,
    preemptive: u32 = none,
    preemptive_all: bool = false,
    attack: u32,
    pos: Vec,
    height: f32 = 0,
    mode: Target,
    income: f32,
    ready: u32,
    volley: u32 = 0,
    clip: u32 = 0,
    fraction: f32 = 0,
    pending: ?@import("../bloons/bloon.zig").Aim = null,
    due: u32 = 0,
    gate: u32 = none,
    timing: @import("../towers/timing.zig").State = .{},
    last_point: ?@import("../bloons/bloon.zig").Point = null,
    signal: ?@import("../towers/weapon.zig").Signal = null,
    checked: ?u32 = null,
    visible: bool = false,
};

pub const Carrier = struct { host: u32, spec: u32, start: u32 };
pub const ExistingShot = struct {
    sentry: u32 = none,
    queued: bool = false,
    last_collision_check: u32 = 0,
    carrier: ?Carrier = null,
    id: u32,
    weapon: u32,
    attack: u32,
    pos: Vec,
    dir: Vec,
    ttl: u32,
    pierce: f32,
    height: f32,
    elapsed: u32,
    rounds: u32,
    hits: []const u32,
    target: u32 = 0,
    inherit_camo: bool = false,
    step: f32 = 0,
    radius: f32 = 0,
    origin: Vec = .{},
    events: []const EventState = &.{},
    motion: flight.Motion = .{},
    bolt: ?@import("../combat/lightning.zig").Snapshot = null,
};

pub const EventState = struct { count: u32 = 0, ready: u32 = 0 };

pub const Inputs = struct {
    streams: ?@import("../combat/streams.zig").Spec = null,
    tick: u32,
    frame: u32 = 0,
    leaked: bool = false,
    seed: i32 = 0,
    rng: ?@import("../core/random.zig").Stream = null,
    bloons: []const @import("../bloons/bloon.zig").Bloon = &.{},
    lives: f64,
    shield: f64,
    extra_shield: f64 = 0,
    allow_extra_shield: bool = true,
    cash: f64,
    pop_income: f32 = 1,
    next_bloon: u32,
    next_shot: u32,
    paths: []const track.Path,
    terrain: track.Terrain = .{},
    economy: @import("../economy/economy.zig").Input = .{},
    schedule: []const Spawn,
    layers: []const Layer,
    moab_tag: ?u64 = null,
    encounters: []const @import("../boss/spec.zig").Spec = &.{},
    boss_stages: []const @import("../boss/calendar.zig").Stage = &.{},
    effects: []const status.Spec = &.{},
    attacks: []const Attack,
    weapons: []const Weapon,
    allies: []@import("../towers/mixture.zig").Ally = &.{},
    graves: []@import("../towers/necro.zig").Grave = &.{},
    late_round: bool = false,
    providers: []const Provider = &.{},
    pointer: Vec = .{},
    controls: []const supply.Pointer = &.{},
    aircraft: []const @import("../towers/air/air.zig").Setup = &.{},
    scrappers: []const @import("../towers/scrapper.zig").Setup = &.{},
    centers: []const Vec = &.{},
    zones: []const Zone = &.{},
    forests: []const @import("../towers/forest.zig").Setup = &.{},
    momentum: []const @import("../towers/timing.zig").Momentum = &.{},
    timers: []const @import("../towers/abilities/ability.zig").Timer = &.{},
    passives: []const @import("../towers/abilities/ability.zig").Passive = &.{},
    sequences: []const @import("../towers/abilities/ability.zig").Sequence = &.{},
    clock: u32 = 0,
    early: u32 = 0,
    firing: u32,
    shots: []const ExistingShot,
    sentries: []const @import("../towers/sentry.zig").Unit = &.{},

    pub fn validate(inputs: Inputs, caches: []const track.Cache) !void {
        if (inputs.paths.len != caches.len or caches.len == 0 or inputs.firing > inputs.weapons.len) return error.InvalidInputs;
        if (inputs.early > inputs.firing) return error.InvalidAbility;
        if (inputs.streams) |s| if (s.interval == 0 or s.attack >= inputs.attacks.len or s.jitter < 0) return error.InvalidInputs;
        for (inputs.passives) |p| try p.validate(&inputs);
        for (inputs.forests) |forest| try forest.validate(&inputs);
        for (inputs.timers) |timer| {
            if (timer.overfill) |v| if (timer.scrapper >= inputs.scrappers.len or v[0] <= 0) return error.InvalidAbility;
        }
        const cached = caches[0].count != 0;
        for (inputs.paths, caches) |p, cache| {
            if (p.leak <= p.spawn or p.leak > p.length or p.length > 10_000_000 or (cache.count != 0) != cached or
                (!cached and p.segments.len == 0) or (cache.heights != null and cache.height_count == 0) or
                (p.effects.len != 0 and p.effects.len != p.bends.len)) return error.InvalidRoute;
        }
        if (inputs.frame >= max_frames or inputs.bloons.len > max_entities) return error.InvalidClock;
        if (inputs.rng) |rng| if (rng.i > 55 or rng.j > 55 or rng.pending < 0) return error.InvalidRandomState;
        for (inputs.bloons) |b| {
            if (b.held_by != none and b.held_by >= inputs.scrappers.len) return error.InvalidScrapper;
            if (b.layer >= inputs.layers.len or b.path >= caches.len or b.distance < 0) return error.InvalidBloon;
            if (b.shield_hits > inputs.layers[b.layer].shield_hits or
                (b.revive_as != none and (b.revive_as >= inputs.layers.len or inputs.layers[b.revive_as].revive_frames != 0)) or
                (b.tombstone_frames > 0 and (b.revive_as == none or b.hp != 0 or b.tombstone_frames > inputs.layers[b.layer].revive_frames)) or
                (b.revived and (b.hp != 1 or b.revive_as != none))) return error.InvalidBloonVariant;
            if (b.growth_origin != none and b.growth_origin >= inputs.layers.len) return error.InvalidRegrow;
            for (b.lost) |key| if (key >= inputs.layers.len) return error.InvalidRegrow;
            for (b.effects) |e| if (e.spec >= inputs.effects.len or e.weapon >= inputs.weapons.len) return error.InvalidStatus;
        }
        var frame = inputs.frame + 1;
        for (inputs.schedule) |s| {
            if (s.layer >= inputs.layers.len or s.path >= caches.len or s.frame < frame or s.frame > max_frames or s.hp == 0) return error.InvalidSchedule;
            frame = s.frame;
        }
        for (inputs.encounters) |*spec| try spec.validate(inputs.layers.len);
        if (inputs.boss_stages.len != 0) try @import("../boss/calendar.zig").validate(&inputs);
        for (inputs.layers) |layer| {
            if (layer.encounter != none and layer.encounter >= inputs.encounters.len) return error.InvalidBoss;
            if (layer.is_boss and layer.encounter == none) return error.MissingBossBehavior;
            if (layer.collision_axis != none and layer.collision_axis >= inputs.layers.len) return error.InvalidLayer;
            if (layer.hp == 0 or layer.children.len > max_entities) return error.InvalidLayer;
            for (layer.children) |id| if (id >= inputs.layers.len) return error.InvalidLayer;
            if (layer.grow_to != none and layer.grow_to >= inputs.layers.len) return error.InvalidLayer;
            if (layer.revive_frames == 0) {
                if (layer.revive_as != none) return error.InvalidRevival;
            } else if (layer.shield_hits != 0 or layer.revive_as >= inputs.layers.len or
                inputs.layers[layer.revive_as].revive_frames != 0) return error.InvalidRevival;
        }
        for (inputs.attacks) |a| {
            if (a.burst_angles.len != 0 and (a.burst_angles.len != a.burst or a.spread == null)) return error.InvalidBurst;
            for (a.sky) |r| {
                try r.validate(inputs.attacks.len);
                if (r == .chill) if (r.chill.slows) |ids| {
                    for (ids) |id| if (id >= inputs.effects.len) return error.InvalidSkyProjectile;
                };
            }
            if (a.carry) |q| if (!a.rail_bound or q.targets == 0 or q.step < 0) return error.InvalidCarry;
            if (a.alternates.len > 4) return error.TooManyAlternates;
            for (a.alternates) |q| if (q.interval == 0 or q.attack >= inputs.attacks.len) return error.InvalidAttack;
            if (a.undead) |q| if (!q.valid() or q.prince and a.alternate == none) return error.InvalidGrave;
            for (a.levels) |level| if (level >= inputs.attacks.len) return error.InvalidGrave;
            if (a.trance) |r| if (r.speed <= 0 or r.duration == 0 or r.radius < 0) return error.InvalidTrance;
            if (a.falcon) |f| if (f.idle_max < f.idle_min or f.interval == 0 or f.speed <= 0 or f.snap < 0) return error.InvalidFalcon;
            if (a.shark) |s| {
                if (s.thrash >= inputs.attacks.len or s.latch_age == 0 or s.max_time < 0 or s.dps < 0 or
                    s.rate == 0 or s.interval == 0 or s.post > max_frames) return error.InvalidShark;
            }
            if (a.multi_instant > 128 or a.multi_instant != 0 and a.vine == null) return error.InvalidVolley;
            if (a.mixture) |r| if (r.level > 3 or !r.acid and r.level == 0 or r.rate > 1) return error.InvalidRecipe;
            if (a.sentries.len != 0 and a.sentries.len != 1 and a.sentries.len != 4) return error.InvalidSentry;
            if (a.deployment) |cfg| try cfg.validate(inputs.terrain.areas.len);
            for (a.sentries) |v| {
                if (v.attack >= inputs.attacks.len or v.expiry != none and v.expiry >= inputs.attacks.len or v.lifespan == 0) return error.InvalidSentry;
                const child = inputs.attacks[v.attack];
                if (child.animation > 0 or child.sentries.len != 0 or child.supply != null or child.airborne or child.mixture != null) return error.InvalidSentry;
            }
            if (a.morph != none and a.morph >= inputs.layers.len) return error.InvalidMorph;
            if (a.lightning) |rule| {
                if (rule.splits > 32 or rule.reach < 0) return error.InvalidLightning;
            }
            if (a.line) |line| {
                for ([_]u32{ line.first, line.end }) |id| {
                    if (id != none and id >= inputs.attacks.len) return error.InvalidLine;
                }
            }
            for (a.cleanses) |c| {
                if (c.layers.len != inputs.layers.len or (c.lead != 0 and c.pop >= inputs.attacks.len)) return error.InvalidCleanse;
                for (c.layers) |id| if (id != none and id >= inputs.layers.len) return error.InvalidCleanse;
            }
            if (a.fall) |fall| if (fall.duration <= 0) return error.InvalidDuration;
            if (!validRate(a.rate)) return error.InvalidRate;
            if (a.rules) |rules| {
                if (rules.heat) |heat| {
                    if (heat.burn >= inputs.effects.len or heat.area >= inputs.attacks.len or
                        1 + @as(f32, @floatFromInt(heat.limit)) * heat.bonus <= 0) return error.InvalidHeat;
                }
                if (rules.critical) |crit| if (crit.lower == 0 or crit.upper < crit.lower or crit.upper == none or
                    crit.payload >= inputs.attacks.len) return error.InvalidCritical;
            }
            for (a.effects) |id| if (id >= inputs.effects.len) return error.InvalidStatus;
            if (a.arrival) |arrival| if (arrival.samples.len < 2) return error.InvalidTrajectory;
            if (a.curve) |curve| if (!curve.path.valid() or
                curve.ease != null and !curve.ease.?.valid()) return error.InvalidTrajectory;
            if (a.bonus_projectile) |q| if (q.attack >= inputs.attacks.len or q.interval == 0) return error.InvalidBonusProjectile;
            if (a.heat_buff) |q| if (q.duration == 0 or q.tags.len > 8) return error.InvalidHeatBuff;
            if (a.rime) |q| if (q.slow >= inputs.effects.len or q.freeze >= inputs.effects.len or q.burst >= inputs.attacks.len) return error.InvalidFrost;
            if (a.frost_tracking) |q| if (q.minimum <= 0 or q.acceleration <= 0 or q.delay >= a.lifetime) return error.InvalidFrost;
            if (a.missile) |q| if (!q.valid(inputs.attacks.len)) return error.InvalidMissile;
            if (a.duplicates) |q| if (q.count == 0 or q.count > 64 or q.interval == 0) return error.InvalidAttack;
            if (a.other != none and (a.other >= inputs.attacks.len or !a.airborne)) return error.InvalidAttack;
            if (a.paired != none and a.paired >= inputs.attacks.len or
                a.alternate != none and (a.alternate >= inputs.attacks.len or a.swap_every == 0)) return error.InvalidAttack;
            if (a.trap) |q| {
                if (q.capacity <= 0) return error.InvalidTrap;
                if (q.scatter) |s| if (s.count == 0 or s.count > 1000 or s.speed <= 0 or s.distance < 0) return error.InvalidTrap;
            }
            if (a.psi) |q| try q.validate(inputs.attacks.len);
            if (a.ward) |q| if (q.duration == 0 or q.limit == 0 or q.limit > 1000 or q.radius <= 0 or
                q.normal < 0 or q.moab < 0 or a.supply == null) return error.InvalidWard;
            if (a.random_age) |span| if (span[0] == 0 or span[0] > span[1]) return error.InvalidDuration;
            if (a.random_range) |span| if (span[0] < 0 or span[0] > span[1] or span[2] <= 0) return error.InvalidDuration;
            if (a.zombie) |z| if (z.cost == 0 or z.shot >= inputs.attacks.len) return error.InvalidZombie;
            for (a.triggers) |trigger| {
                if (trigger.rail_split) |q| if (q.count == 0 or q.count > 1000 or q.spacing < 0) return error.InvalidRailSplit;
                if (trigger.child >= inputs.attacks.len or trigger.every == 0 or trigger.kind == .cluster and trigger.minimum == 0) return error.InvalidTrigger;
            }
            if (a.lifetime == 0 or a.pierce <= 0 or a.count == 0 or a.count > 1000 or a.period == 0 or
                a.burst == 0 or a.missed_rate < 0 or a.missed_rate > 1) return error.InvalidAttack;
        }
        for (inputs.effects) |spec| {
            if (spec.haunt) |h| if (h.attack >= inputs.attacks.len or h.mana > 800) return error.InvalidHaunt;
            if (spec.dot != none and spec.dot >= inputs.attacks.len) return error.InvalidStatus;
            if (spec.event != .none and spec.payload >= inputs.attacks.len) return error.InvalidStatus;
            if (spec.event == .UnstableConcoctionSplashModel and spec.unstable.len != inputs.layers.len) return error.InvalidStatus;
            for (spec.unstable) |id| if (id >= inputs.attacks.len) return error.InvalidStatus;
        }
        for (inputs.momentum) |m| if (m.threshold <= 0) return error.InvalidMomentum;
        for (inputs.aircraft) |s| if (!s.valid()) return error.InvalidAircraft;
        for (inputs.graves) |g| if (!g.valid(inputs.paths.len)) return error.InvalidGrave;
        for (inputs.zones) |z| if (z.air != none and z.air >= inputs.aircraft.len) return error.InvalidAircraft;
        for (inputs.scrappers, 0..) |s, index| {
            if (s.weapon >= inputs.firing or inputs.weapons[s.weapon].scrapper != index or
                s.hit >= inputs.attacks.len or s.interval == 0 or s.speed <= 0) return error.InvalidScrapper;
        }
        for (inputs.weapons, 0..) |w, i| {
            if (w.grave != none and w.grave >= inputs.graves.len) return error.InvalidGrave;
            if (i < inputs.firing and w.attack < inputs.attacks.len and
                inputs.attacks[w.attack].undead != null and w.grave == none) return error.InvalidGrave;
            if (w.nest) |*nest| {
                if (i >= inputs.firing or w.attack >= inputs.attacks.len or inputs.attacks[w.attack].falcon == null or
                    nest.initial.carried.len > max_entities) return error.InvalidFalcon;
                if (nest.initial.drop) |d| if (!d.valid(caches.len)) return error.InvalidFalcon;
                if (nest.selected) |d| if (!d.valid(caches.len)) return error.InvalidFalcon;
            }
            if (w.drag) |d| {
                if (d.bite >= inputs.attacks.len or inputs.attacks[d.bite].shark == null or d.layer >= inputs.layers.len or
                    d.started > inputs.tick or d.ends <= d.started) return error.InvalidShark;
            }
            if ((i < inputs.early) != (w.activation != null)) return error.InvalidAbility;
            if (w.activation) |t| {
                if (t.sequence != none and (t.sequence >= inputs.sequences.len or
                    t.phase >= inputs.sequences[t.sequence].count or
                    inputs.sequences[t.sequence].owner != w.owner)) return error.InvalidAbility;
            }
            if (w.activation) |trigger| if (trigger.main_rotation and w.control == none) return error.InvalidAbility;
            if (w.scrapper != none and w.scrapper >= inputs.scrappers.len) return error.InvalidScrapper;
            if (w.air != none and w.air >= inputs.aircraft.len) return error.InvalidAircraft;
            if (w.delayed) |b| if ((w.air == none and b.ground == null) or b.attack >= inputs.attacks.len) return error.InvalidBurst;
            if (i < inputs.firing and w.attack < inputs.attacks.len and inputs.attacks[w.attack].airborne and w.air == none)
                return error.MissingAircraft;
            if (w.momentum != none and w.momentum >= inputs.momentum.len) return error.InvalidMomentum;
            if (w.variants) |variants| {
                if (w.recipient >= inputs.allies.len) return error.InvalidRecipient;
                for (variants) |v| if (v >= inputs.attacks.len) return error.InvalidRecipe;
            }
            if (w.control != none and w.control >= inputs.controls.len) return error.InvalidPointer;
            if (w.stream and w.control == none) return error.InvalidPointer;
            if ((i < inputs.firing or w.attack != none) and w.attack >= inputs.attacks.len or
                w.gate != none and w.gate >= inputs.attacks.len) return error.InvalidWeapon;
        }
        for (inputs.sentries) |s| {
            if (s.slot >= inputs.weapons.len or s.spawner >= inputs.attacks.len or s.choice >= inputs.attacks[s.spawner].sentries.len) return error.InvalidSentry;
        }
        for (inputs.shots) |s| {
            if (s.motion.rail) |r| if (r.path >= inputs.paths.len) return error.InvalidTrack;
            if (s.carrier) |host| if (host.spec >= inputs.effects.len) return error.InvalidCarrier;
            if (s.weapon >= inputs.weapons.len or s.attack >= inputs.attacks.len or s.ttl == 0 or s.pierce < 0 or
                (s.pierce == 0 and !inputs.attacks[s.attack].keep_empty)) return error.InvalidProjectile;
            if (s.events.len != 0 and s.events.len != inputs.attacks[s.attack].triggers.len) return error.InvalidTrigger;
            const choices = inputs.attacks[s.attack].sentries.len;
            if (choices != 0 and s.motion.choice >= choices) return error.InvalidSentry;
        }
    }
};
