//! Small transitions with no dependency on the game, tapes or exported assets.
const std = @import("std");
const projectile = @import("../combat/projectile.zig");
const flight = @import("../combat/flight.zig");
const bloon = @import("../bloons/bloon.zig");
const weapons = @import("../towers/weapon.zig");
const rounds = @import("round.zig");
const eval = @import("../combat/eval.zig");
const line = @import("../combat/line.zig");
const impact = @import("../combat/impact.zig");
const model = @import("../catalog/model.zig");
const World = @import("world.zig").World;
const Bloon = bloon.Bloon;
const status = @import("../bloons/status.zig");
const damage = @import("../combat/damage.zig");
const variants = @import("../towers/variants.zig");
const expect = std.testing.expect;
const equal = std.testing.expectEqual;

const attack = model.Attack{ .step = 1, .lifetime = 30, .damage = 1, .pierce = 1, .radius = 1, .period = 30, .reach = 10, .camo = false, .sees_camo = false };
const layer = model.Layer{ .hp = 1, .step = 1, .speed = 1, .radius = 1, .danger = 1, .cash = 1, .leak = 1, .properties = 0, .camo = false, .moab = false, .distribute = true, .grow_frames = 180 };
const host = Bloon{ .id = 1, .path = 0, .layer = 0, .hp = 1, .pos = .{}, .distance = 20 };

test "secondary fan turns from the parent before applying the ordinary arc" {
    const arcAngle = @import("../combat/emission.zig").arcAngle;
    var child = attack;
    child.behaviors = &.{.{ .projectile_fan = .{ -50, 25 } }};
    try equal(@as(f32, -20), arcAngle(&child, 30, 0));
    try equal(@as(f32, 80), arcAngle(&child, 30, 4));
    try equal(@as(f32, -28.609703063964844), arcAngle(&child, -28.609705, 2));
    child.behaviors = &.{.{ .projectile_fan = .{ -67.5, 45 } }};
    child.offset = 22.5;
    child.arc_step = 15;
    for ([_]f32{ -60, 0, 60, 120 }, 0..) |expected, i| {
        try equal(expected, arcAngle(&child, 30, @intCast(i)));
    }
    child.behaviors = &.{};
    try equal(@as(f32, 52.5), arcAngle(&child, 30, 3));
}

fn setup(a: std.mem.Allocator, layers: []const model.Layer, effects: []const status.Spec) !World {
    return World.initPrepared(a, .{
        .tick = 100,
        .clock = 100,
        .lives = 1,
        .shield = 0,
        .cash = 0,
        .next_bloon = 2,
        .next_shot = 1,
        .paths = &.{.{ .length = 100, .spawn = 0, .leak = 100, .segments = &.{.{ 0, 0, 1, 0, 100 }} }},
        .layers = layers,
        .effects = effects,
        .attacks = &.{attack},
        .weapons = &.{.{ .owner = 1, .attack = 0, .pos = .{}, .mode = .First, .income = 1, .ready = 0 }},
        .zones = &.{.{ .pos = .{}, .radius = 10, .group = 1, .exclude = 0, .include = 0, .invisible = false, .scale = 1, .grow = true }},
        .firing = 1,
        .schedule = &.{},
        .shots = &.{},
        .bloons = &.{host},
    }, &.{.{ .count = 0, .height_count = 0, .heights = null, .points = &.{} }});
}

test "a split sibling with two Rime timers thaws with one slow and one cold bonus" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const base = try setup(arena.allocator(), &.{layer}, &.{});
    var slow = status.grow_block;
    slow.kind = .SlowModel;
    slow.name = "mark";
    slow.speed = 0.5;
    slow.cold_bonus = 5;
    slow.frames = std.math.maxInt(i32);
    slow.layers = std.math.maxInt(i32);
    var ice = status.grow_block;
    ice.kind = .FreezeModel;
    ice.name = "Freeze";
    ice.speed = 0;
    ice.frames = 150;
    ice.layers = 3;
    var shard = attack;
    shard.setBehaviors(&.{.{ .rime = .{ .slow = 0, .freeze = 1, .burst = 0 } }});
    var data = base.data;
    data.attacks = &.{shard};
    data.effects = &.{ slow, ice };
    var w = try World.initPrepared(base.alloc, data, base.caches);
    const b = &w.bloons.items[0];
    try status.attach(&w, b, 0, 0, 0);
    b.elapsed = 79;
    try status.degrade(&w, b, false, true);
    try status.publish(&w, b, true);
    try status.attach(&w, b, 1, 0, 0);
    try status.attach(&w, b, 0, 0, 0);
    try status.update(&w, 0, 228, .before_move);
    try expect(b.frozen);
    try status.update(&w, 0, 229, .before_move);
    try expect(!b.frozen);
    try equal(2, b.effects.len);
    try equal(@as(f32, 0.5), b.speed.?);
    try equal(5, b.cold_bonus);
}

test "offset attack aims from its independent origin and can eject there" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var local = attack;
    local.eject = .{ 0, 2, 0 };
    var primary = w.data.weapons[0];
    primary.controller = true;
    var secondary = primary;
    secondary.controller = false;
    secondary.slot = 1;
    secondary.attack = 1;
    w.data.weapons = &.{ primary, secondary };
    var cycles = [_]weapons.Cycle{ w.cycles[0], w.cycles[0] };
    w.cycles = &cycles;
    cycles[0].heading = 90;
    w.bloons.items[0].pos = .{ .x = 3, .y = 5 };
    for ([_]bool{ false, true }, 0..) |eject, i| {
        local.behaviors = &.{.{ .attack_origin = .{ .offset = .{ 3, 0 }, .independent = true, .eject = eject } }};
        w.data.attacks = &.{ attack, local };
        try weapons.advance(&cycles[1], &w, 1, .{ .id = host.id });
        try equal(90, cycles[0].heading);
        try equal(0, cycles[1].heading);
        try equal(@as(f32, if (eject) 3 else 0), w.shots.items[i].pos.x);
        try equal(2, w.shots.items[i].pos.y);
        w.tick += attack.period;
    }
}

test "a secondary using main rotation borrows the heading during a throw" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var primary = attack;
    primary.behaviors = &.{.{ .rotate_during_throw = true }};
    var secondary = attack;
    secondary.behaviors = &.{.{ .use_main_rotation = true }};
    w.data.attacks = &.{ primary, secondary };
    var pair = [_]model.Weapon{ w.data.weapons[0], w.data.weapons[0] };
    pair[0].controller = true;
    pair[1].attack = 1;
    pair[1].slot = 1;
    pair[1].scrapper = 0;
    w.data.weapons = &pair;
    var states = [_]@import("../towers/scrapper.zig").State{.{ .direction = .{}, .scrap = 0 }};
    w.scrappers = &states;
    var cycles = [_]weapons.Cycle{ w.cycles[0], w.cycles[0] };
    w.cycles = &cycles;
    cycles[0].heading = 90;
    cycles[0].pending = .{ .id = host.id };
    w.bloons.items[0].pos.y = 5;
    try weapons.advance(&cycles[1], &w, 1, .{ .id = host.id });
    try equal(1, w.shots.items[0].dir.x);
    cycles[0].pending = null;
    w.tick += attack.period;
    try weapons.advance(&cycles[1], &w, 1, .{ .id = host.id });
    try equal(1, w.shots.items[1].dir.y);
}

test "pursuit follows the path leader snapshot and ignores a later change in rank" {
    const air = @import("../towers/air/air.zig");
    const specs = @import("../catalog/types/air.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var second = host;
    second.id = 2;
    second.distance = 19;
    try w.addBloon(second);
    try w.targets.begin(Bloon, model.Layer, w.bloons.items, w.factoryOrder(), w.data.layers, w.data.paths, &.{}, w.alloc, null);
    w.bloons.items[1].distance = 30;
    var heli = std.mem.zeroes(specs.Heli);
    heli.pursuit = 5;
    heli.stop = 100;
    heli.slow = 101;
    heli.end_force = 1;
    const cfg = specs.Config{ .speed = 60, .turn = 1, .heli = heli };
    const wing = try cfg.setup(.Pursuit, .{}, 0, &.{}, 0);
    w.data.aircraft = &.{wing};
    var aircraft = [_]specs.State{wing.initial};
    w.aircraft = &aircraft;
    var pilot = w.data.weapons[0];
    pilot.air = 0;
    air.advance(&aircraft[0], &w, pilot);
    try equal(@as(f32, 25.5), aircraft[0].destination.?.x);
}

test "Comanche shares pursuit offsets with Heli Pilots in the same mode" {
    const air = @import("../towers/air/air.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    try w.targets.begin(Bloon, model.Layer, w.bloons.items, w.factoryOrder(), w.data.layers, w.data.paths, &.{}, w.alloc, null);
    var h = std.mem.zeroes(air.Heli);
    h.pursuit = 5;
    h.stop = 100;
    h.slow = 101;
    h.end_force = 1;
    const cfg = air.Config{ .speed = 60, .turn = 1, .heli = h };
    const pilot = try cfg.setup(.Pursuit, .{}, 0, &.{}, 0);
    var touch = pilot;
    touch.mode = .FollowTouch;
    var child = pilot;
    child.reinforcement = true;
    w.data.aircraft = &.{ pilot, touch, child };
    var aircraft = [_]air.State{ pilot.initial, touch.initial, child.initial };
    w.aircraft = &aircraft;
    var weapon = w.data.weapons[0];
    weapon.air = 2;
    air.advance(&aircraft[2], &w, weapon);
    try equal(25.5, aircraft[2].destination.?.x);
    try equal(15, aircraft[2].destination.?.y);
}

test "an invulnerable leader stays out of the strong target cache" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    w.bloons.items[0].invulnerable = true;
    var next = host;
    next.id = 2;
    next.distance = 10;
    try w.addBloon(next);
    try w.targets.begin(Bloon, model.Layer, w.bloons.items, w.factoryOrder(), w.data.layers, w.data.paths, &.{}, w.alloc, null);
    try equal(@as(u32, 1), w.targets.preferred(.{ .last = false, .strong = true, .exclude_camo = false, .exclude_moab = false }));
}

test "degree one doubles direct and periodic Elite damage and survives a bank fork" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var spec = status.grow_block;
    spec.dot = 1;
    var gun = attack;
    gun.effects = &.{0};
    const base = [_]model.Attack{ gun, attack };
    var bank = variants.Bank{ .base_specs = &.{spec}, .elite_layers = &.{3} };
    var rules = std.mem.zeroes(@import("../towers/paragon.zig").Rules);
    rules.degreeCount = 100;
    rules.damageIncreaseForDegrees = 1;
    rules.bonusBossDamagePerDegrees = 20;
    const id = try bank.derive(arena.allocator(), &base, 0, .{}, &.{.{ .kind = .paragon, .value = 1, .degrees = &rules }});
    const copy = try bank.clone(arena.allocator());
    const main = copy.get(&base, id);
    const periodic = copy.get(&base, copy.statuses()[main.effects[0]].dot);
    for ([_]*const model.Attack{ main, periodic }) |a| {
        try equal(1, eval.directDamage(a, &layer, 0));
        try equal(2, eval.directDamage(a, &layer, 3));
        try expect(a.modifiers[0].by_id.ptr == copy.elite_layers.ptr);
    }
}

test "air rotation yields to a shorter live attack and releases it on target loss" {
    const air = @import("../towers/air/air.zig");
    const specs = @import("../catalog/types/air.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    const cfg = specs.Config{ .circle = 20, .speed = 60, .turn = 1 };
    const wing = try cfg.setup(.First, .{}, 0, &.{}, 0);
    var aircraft = [_]specs.State{wing.initial};
    w.aircraft = &aircraft;
    aircraft[0].pos = .{ .x = 7 };
    var gun = attack;
    gun.behaviors = &.{.{ .rotate_air_unit = .{ .center = false } }};
    var missile = gun;
    missile.reach *= 2;
    w.data.attacks = &.{gun};
    var pilot = w.data.weapons[0];
    pilot.air = 0;
    w.data.weapons = &.{pilot};
    w.cycles[0].tracked = .{ .id = host.id, .offset = .{} };
    air.faceTarget(&w, pilot, &gun, .{ .x = 7, .y = 1 });
    air.faceTarget(&w, pilot, &missile, .{ .x = 8 });
    try equal(0, aircraft[0].angle);
    w.bloons.items[0].hp = 0;
    air.faceTarget(&w, pilot, &missile, .{ .x = 8 });
    try equal(90, aircraft[0].angle);
    const edge = air.pursuitPoint(.{ .x = 147 }, .{ .x = 153, .y = 8 }).?;
    try equal(150, edge.x);
    try equal(9, edge.y);
    try expect(air.pursuitPoint(.{ .x = 151 }, .{ .x = 160 }) == null);
}

test "Strong potion morph credits the removed subtree and preserves the final red" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var strong = layer;
    strong.danger = 2;
    strong.morphable = true;
    strong.total_layers = 7;
    strong.below = 6;
    var w = try setup(arena.allocator(), &.{ layer, strong }, &.{});
    var potion = attack;
    potion.behaviors = &.{.{ .morph = 0 }};
    w.data.attacks = &.{potion};
    var weapon = w.data.weapons[0];
    weapon.mode = .Strong;
    w.data.weapons = &.{weapon};
    try w.addBloon(.{ .id = 2, .path = 0, .layer = 1, .hp = 1, .pos = .{ .x = 5 }, .distance = 10 });
    try weapons.advance(&w.cycles[0], &w, 0, null);
    try equal(2, w.shots.items[0].target);
    try damage.strike(&w, &w.shots.items[0], 1);
    try equal(0, w.bloons.items[1].layer);
    try equal(1, w.bloons.items[1].hp);
    try equal(6, w.cycles[0].pops);
    try equal(6, w.cycles[0].damage);
}

test "scrap display draws XYZ for each nonzero addition even at capacity" {
    const scrapper = @import("../towers/scrapper.zig");
    var rng = @import("../core/random.zig").Stream.init(42);
    var expected = rng;
    var state = scrapper.State{ .direction = .{}, .scrap = 0 };
    scrapper.addScrap(&state, &rng, 1, 0, 3);
    scrapper.addScrap(&state, &rng, 1, 1, null);
    try equal(expected.draws, rng.draws);
    scrapper.addScrap(&state, &rng, 1, 3, 0);
    for (0..3) |_| _ = expected.double();
    try equal(1, state.scrap);
    try equal(expected.next(), rng.next());
}

test "a slow mutation rejected by BAD immunity excludes only the BAD tag" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Node = @import("../ingest/json.zig").Node;
    var layers = @import("../ingest/layers.zig").Table{ .a = a, .source = .{}, .info = &.{}, .layers = &.{}, .order = &.{} };
    var bad = layer;
    bad.tags = try layers.tag("Bad");
    bad.bad = true;
    var w = try setup(arena.allocator(), &.{ layer, bad }, &.{});
    var zone = w.data.zones[0];
    zone.grow = false;
    zone.scale = 0.5;
    const rule = try Node.parse(a,
        \\{"name":"ScrapperSlow","exclude":["Boss"],"grow":false}
    );
    zone.exclude = try @import("../ingest/support.zig").zoneExclusions(&layers, rule);
    try expect(zone.exclude & try layers.tag("Boss") != 0);
    w.data.zones = &.{zone};
    var ordinary = host;
    var immune = host;
    immune.layer = 1;
    _ = try bloon.move(&ordinary, &w);
    _ = try bloon.move(&immune, &w);
    try equal(0.5, ordinary.zone_scale);
    try equal(1, immune.zone_scale);
}

test "locked process registrations and their forks drain independently in creation order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var list = @import("process.zig").ProcessList{ .alloc = a };
    try list.register(.{ .bloon = 9 });
    list.lock();
    try list.register(.{ .child_weapon = 1 });
    try list.register(.{ .shot = 8 });
    _ = try list.registerEffect(9);
    try equal(1, list.active.items.len);
    var fork = try list.clone(a);
    try expect(fork.locked);
    for ([_]*@TypeOf(list){ &list, &fork }) |branch| {
        try branch.register(.{ .sentry = 4 });
        try branch.unlock();
        try equal(0, branch.pending.items.len);
        try equal(5, branch.active.items.len);
    }
    try std.testing.expectEqualDeep(list.active.items, fork.active.items);
    fork.rebind(&.{ 1, 0 }, 2);
    try equal(0, fork.active.items[1].child_weapon);
    try equal(1, list.active.items[1].child_weapon);
    try equal(2, try fork.registerEffect(9));
    try equal(1, list.effect_order);
}

test "the 60 tick process flush drops dead handles stably and keeps queued shots" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{dot("acid", 30)});
    const list = &w.process_list;
    try list.register(.{ .shot = 99 });
    try status.attach(&w, &w.bloons.items[0], 0, 0, 0);
    try list.register(.{ .bloon = 7 });
    try (projectile.Emission{ .weapon = 0, .attack = 0, .pos = .{} }).release(&w);
    try list.register(.{ .sentry = 8 });
    w.tick = 59;
    try rounds.flushBloons(&w, false);
    try equal(6, list.active.items.len);
    w.tick = 60;
    try rounds.flushBloons(&w, false);
    try equal(3, list.active.items.len);
    try equal(host.id, list.active.items[0].bloon);
    try equal(1, list.active.items[1].timed_effect.order);
    try equal(1, list.active.items[2].shot);
    try status.clear(&w, &w.bloons.items[0], &.{"acid"});
    try rounds.flushBloons(&w, true);
    try equal(2, list.active.items.len);
    try equal(1, list.active.items[1].shot);
}

test "catalog imports honor saved boundaries and give legacy timers independent identities" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const base = try setup(arena.allocator(), &.{layer}, &.{dot("acid", 1)});
    var data = base.data;
    var first = host;
    var second = host;
    second.id = 2;
    const timer = status.Active{ .spec = 0, .weapon = 0, .expires = 10, .layers = 1, .due = 101, .start = 0 };
    var saved = timer;
    saved.registration = .{ .order = 7, .bloon = 2, .shot = 2 };
    first.effects = &.{saved};
    second.effects = &.{timer};
    data.bloons = &.{ first, second };
    data.sentries = &.{.{ .id = 4, .next_bloon = 2, .next_shot = 1, .slot = 0, .spawner = 0, .choice = 0, .pos = .{}, .height = 0, .mode = .First, .expires = 110 }};
    data.shots = &.{.{ .id = 1, .weapon = 0, .attack = 0, .pos = .{}, .dir = .{}, .ttl = 10, .pierce = 1, .height = 0, .elapsed = 1, .rounds = 0, .hits = &.{} }};
    const w = try World.initPrepared(base.alloc, data, base.caches);
    const entries = w.process_list.active.items;
    try equal(6, entries.len);
    try equal(1, entries[0].bloon);
    try equal(4, entries[1].sentry);
    try equal(1, entries[2].shot);
    try equal(7, entries[3].timed_effect.order);
    try equal(2, entries[4].bloon);
    try equal(8, entries[5].timed_effect.order);
    try equal(8, w.bloons.items[1].effects[0].registration.order);
    try equal(0, data.bloons[1].effects[0].registration.order);
}

test "SubTowerFilter counts the launcher in flight and one plane for multiple weapons" {
    const carrier = @import("../towers/air/carrier.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var launcher = attack;
    launcher.continuous = true;
    launcher.collidable = false;
    launcher.step = 0;
    launcher.period = 1;
    launcher.lifetime = 1;
    launcher.eject = .{ 0, 0, 3.5 };
    launcher.behaviors = &.{.{ .carrier = &.{
        .name = "Fighter",
        .height = 250,
        .count = 1,
        .range = 200,
        .reset = true,
        .mode = .First,
        .speed = 50,
        .turn = 0.025,
        .fighter = .{ .trigger = 40, .flyover = 90, .view = 360 },
        .weapons = &.{ .{ .attack = 1 }, .{ .attack = 2 } },
    } }};
    var gun = attack;
    gun.reach = 200;
    gun.airborne = true;
    gun.collidable = false;
    var radial = gun;
    radial.continuous = true;
    w.data.attacks = &.{ launcher, gun, radial };
    try expect(!carrier.limited(&w, 0, 1));
    try rounds.advance(&w);
    try equal(1, w.fires.items.len);
    try equal(1, w.shots.items.len);
    try equal(0, w.aircraft.len);
    const launch = w.shots.items[0];
    try equal(3.5, launch.height);
    try expect(carrier.limited(&w, 0, 1));

    // The spawner is ready again before its projectile exhausts.
    try rounds.advance(&w);
    try equal(0, w.fires.items.len);
    try equal(0, w.shots.items.len);
    try equal(1, w.aircraft.len);
    try equal(launch.pos, w.aircraft[0].pos);
    try equal(253.5, w.aircraft[0].height);
    try expect(carrier.limited(&w, 0, 1));
    try expect(!carrier.limited(&w, 0, 2));
    const entries = w.process_list.active.items;
    try equal(launch.id, entries[1].shot);
    try equal(1, entries[2].child_weapon);
    try equal(2, entries[3].child_weapon);
    try equal(1, entries[4].fighter_movement);
    const plane = w.cycles[1].plane.?;
    try expect(w.cycles[2].plane == plane);
    try equal(w.tick, plane.born);
    try equal(w.data.weapons[0].owner, plane.parent);

    try rounds.advance(&w);
    try equal(2, w.fires.items.len);
    for (w.fires.items, w.shots.items, 1..) |fire, shot, i| {
        try equal(i, fire.attack);
        try equal(plane.key, fire.owner);
        try equal(launch.pos, shot.pos);
    }
    try expect(w.aircraft[0].pos.y != plane.pos.y);
}

test "fighter weapons and movement rebind together and retire with their slots" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    const list = &w.process_list;
    list.lock();
    try list.register(.{ .child_weapon = 1 });
    try list.register(.{ .child_weapon = 2 });
    try list.register(.{ .fighter_movement = 1 });
    list.rebind(&.{ 0, 3, 4 }, 5);
    try list.unlock();
    try equal(4, list.active.items.len);
    try equal(3, list.active.items[1].child_weapon);
    try equal(4, list.active.items[2].child_weapon);
    try equal(3, list.active.items[3].fighter_movement);

    // Remaining projectiles can retain credit without a live fighter.
    list.rebind(&.{ 0, 1, 2, 2, 3 }, 2);
    try list.flush(&w);
    try equal(1, list.active.items.len);
    try equal(host.id, list.active.items[0].bloon);
}

test "wave, Phoenix, sentry, queued shots and damage delegate take their creation turns" {
    const events = @import("events.zig");
    const air = @import("../catalog/types/air.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var parent = layer;
    parent.children = &.{ 1, 1 };
    var survivor = layer;
    survivor.hp = 2;
    var w = try setup(arena.allocator(), &.{ parent, survivor }, &.{dot("acid", 1)});
    var dart = attack;
    dart.reach = 100;
    dart.collidable = false;
    var deploy = dart;
    deploy.behaviors = &.{.{ .sentries = &.{.{ .attack = 0, .lifespan = 10 }} }};
    w.data.attacks = &.{ dart, deploy };
    const cfg = air.Config{ .circle = 20, .speed = 60, .turn = 1 };
    const wing = try cfg.setup(.First, .{}, 0, &.{}, 0);
    var aircraft = [_]air.State{wing.initial};
    w.aircraft = &aircraft;
    w.data.aircraft = &.{wing};
    var child = w.data.weapons[0];
    child.slot = @import("../towers/subtower.zig").Phoenix.slot;
    child.controller = true;
    child.air = 0;
    w.data.weapons = &.{child};
    w.data.schedule = &.{.{ .frame = 1, .path = 0, .layer = 1, .hp = 1 }};
    var shot = projectile.Shot{ .id = 1, .weapon = 0, .attack = 1, .pos = .{}, .dir = .{}, .ttl = 1, .pierce = 1, .height = 0, .step = 0, .radius = 1, .origin = .{} };
    try w.addShot(shot);
    w.next_shot = 2;
    try rounds.advance(&w);
    try equal(0, w.fires.items.len);
    try equal(0, w.bloons.items[1].distance);
    try equal(2, w.process_list.active.items[2].bloon);
    try equal(0, w.process_list.active.items[3].child_weapon);
    try equal(1, w.process_list.active.items[4].sentry);

    // Register in the opposite order to publication. The factory must
    // collide 3 before 2, while travel surrounds the periodic split.
    shot.id = 2;
    shot.attack = 0;
    shot.ttl = 5;
    try w.queueShot(shot);
    try status.attach(&w, &w.bloons.items[0], 0, 0, 0);
    shot.id = 3;
    try w.addShot(shot);
    w.next_shot = 4;
    try w.flush();
    var rows: [64]events.Event = undefined;
    var log = events.Buffer{ .tick = 102, .last = 102, .rows = &rows };
    w.events = &log;
    try rounds.advance(&w);
    var turns: std.ArrayList(events.Kind) = .empty;
    var travel: std.ArrayList(u32) = .empty;
    for (rows[0..log.count]) |event| switch (event.kind) {
        .collision, .movement, .emitted, .split => try turns.append(w.alloc, event.kind),
        .travel => {
            try turns.append(w.alloc, event.kind);
            try travel.append(w.alloc, event.shot.?);
        },
        else => {},
    };
    try std.testing.expectEqualSlices(events.Kind, &.{ .collision, .collision, .movement, .movement, .emitted, .emitted, .travel, .split, .travel }, turns.items);
    try std.testing.expectEqualSlices(u32, &.{ 2, 3 }, travel.items);
    try equal(3, rows[0].shot.?);
    try equal(2, rows[1].shot.?);
    try equal(model.none, w.shots.items[2].sentry);
    try equal(1, w.shots.items[3].sentry);
    try equal(3, w.bloons.items.len);
    try equal(1, w.bloons.items[1].distance);
    const birth_distance = w.bloons.items[2].distance;
    try equal(2, w.bloons.items[2].hp);
    try rounds.advance(&w);
    try equal(3, w.bloons.items.len);
    try equal(birth_distance + 1, w.bloons.items[2].distance);
    try equal(1, w.bloons.items[2].hp);
}

test "a line samples each diameter once and ages without another collision pass" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var target = layer;
    target.radius = 5;
    var w = try setup(arena.allocator(), &.{target}, &.{});
    var a = attack;
    a.behaviors = &.{.{ .line = .{ .to_target = true, .from_target = 0, .speed = 0, .through = true, .shared = false, .first = model.none, .end = model.none } }};
    w.data.attacks = &.{a};
    var shot = projectile.Shot{
        .id = 3,
        .weapon = 0,
        .attack = 0,
        .pos = .{},
        .dir = .{ .x = 1 },
        .ttl = 3,
        .pierce = 8,
        .height = 0,
        .step = 0,
        .radius = 5,
        .origin = .{},
    };
    var beam = line.State{};
    // The center is nine units off the ray but more than ten from
    // either sample at x = 5 and x = 15.
    w.bloons.items[0].pos = .{ .x = 10, .y = 9 };
    try w.collisions.beginFill(w.alloc, 1);
    w.collisions.add(0, w.bloons.items[0].pos, target.radius);
    try line.emit(&beam, &w, a.get(.line).?, &shot, .{}, .{ .x = 20 });
    try equal(0, w.contacts.items.len);
    w.bloons.items[0].pos.x = 5;
    for (0..3) |_| try projectile.checkCollisions(&shot, &w);
    try equal(0, shot.ttl);
    try equal(8, shot.pierce);
    try equal(1, w.bloons.items[0].hp);
    var next = shot;
    next.ttl = 3;
    next.elapsed = 0;
    try line.emit(&beam, &w, a.get(.line).?, &next, .{}, .{ .x = 20 });
    try equal(1, w.contacts.items.len);
    try equal(0, w.bloons.items[0].hp);
}

test "removing fortification credits effective health including descendants" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var layers: [2]model.Layer = @splat(layer);
    layers[0].fortified = true;
    layers[0].hp = 10;
    layers[0].below = 100;
    layers[1].hp = 5;
    layers[1].below = 60;
    var w = try setup(arena.allocator(), &layers, &.{});
    const b = &w.bloons.items[0];
    b.hp = 6;
    const clean = impact.Cleanse{ .layers = &.{ 1, 1 }, .damage = false, .exclude = 0, .require = 0, .lead = 0 };
    try expect(!try impact.apply(&clean, &w, b, 0, false));
    try equal(3, b.hp);
    try equal(43, w.cycles[0].damage);
    try expect(!try impact.apply(&clean, &w, b, 0, false));
    try equal(43, w.cycles[0].damage);
}

test "static range masks keep boundary hits and fall back for off-track targets" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var points: [1100]@import("../core/track.zig").Vec = @splat(.{ .x = 50 });
    points[350].x = 12;
    w.caches = &.{.{ .count = points.len, .points = &points, .heights = null, .height_count = 0 }};
    w.cached = true;
    var slots = [_]model.Weapon{ w.data.weapons[0], w.data.weapons[0] };
    slots[1].pos.x = 100;
    w.data.weapons = &slots;
    w.data.firing = 2;
    var cycles = [_]weapons.Cycle{ w.cycles[0], w.cycles[0] };
    w.cycles = &cycles;
    w.weapon_order.slots = try w.alloc.dupe(u32, &.{ 0, 1 });
    for (&cycles, 0..) |*c, i| c.ordinary = weapons.ordinary(&w, i);
    try w.targets.coverage.prepare(&w);
    const b = &w.bloons.items[0];
    b.distance = 6.9;
    cycles[1].had_valid_target = true;
    try rounds.advance(&w);
    try expect(!w.targets.coverage.misses(0));
    try expect(w.targets.coverage.misses(1));
    try expect(cycles[0].had_valid_target);
    try expect(w.shots.items[0].straight);
    try expect(cycles[1].initialized and !cycles[1].had_valid_target);
    cycles[1].ready = w.tick + 10;
    cycles[1].had_valid_target = true;
    try rounds.advance(&w);
    try expect(w.targets.coverage.misses(0));
    try expect(cycles[1].had_valid_target);
    b.lift = .{};
    try rounds.advance(&w);
    try expect(!w.targets.coverage.misses(0) and !w.targets.coverage.misses(1));
}

test "an off-track blimp must overlap a collision circle to be targeted" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var blimp = layer;
    blimp.moab = true;
    blimp.radius = 10;
    blimp.circles = &.{.{ 3, 0, 2 }};
    var w = try setup(arena.allocator(), &.{blimp}, &.{});
    w.cached = true;
    const b = &w.bloons.items[0];
    b.lift = .{};
    b.pos.x = 15;
    try w.collisions.beginFill(w.alloc, 1);
    w.collisions.add(0, b.pos, blimp.radius);
    const weapon = w.data.weapons[0];
    w.collisionAxis(0).* = .{ .y = 1 };
    try expect(bloon.select(&w, weapon, &attack, null, null) == null);
    w.collisionAxis(0).* = .{ .y = -1 };
    try expect(bloon.select(&w, weapon, &attack, null, null) != null);
}

test "an attack after movement selects the old segment and aims at the live actor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var points: [400]@import("../core/track.zig").Vec = @splat(.{ .x = 20 });
    points[350].x = 3.5;
    w.caches = &.{.{ .count = points.len, .points = &points, .heights = null, .height_count = 0 }};
    w.cached = true;
    w.bloons.items[0].pos.x = 20;
    const select = bloon.select;
    const weapon = w.data.weapons[0];
    try expect(select(&w, weapon, &attack, null, null) == null);
    w.targets.segments = &.{.{ .path = 0, .distance = 6.9 }};
    const aim = select(&w, weapon, &attack, null, null) orelse return error.MissingTarget;
    try equal(host.id, aim.id);
    try equal(0, aim.offset.x);
    try equal(20, w.bloons.items[0].pos.x);
}

test "fractional pierce carries across pellets independently of life bonuses" {
    var state = @import("../towers/timing.zig").State{};
    const pierce: f32 = 2.1599998;
    for (0..6) |_| try equal(pierce, state.emittedPierce(pierce));
    try equal(0, state.extra(.{ 0.5, 1 }, 1, 1));
    try equal(pierce + 1, state.emittedPierce(pierce));
    try equal(1, state.extra(.{ 0.5, 1 }, 1, 1));
    try equal(pierce, state.emittedPierce(pierce));
}

test "the extra shot shares the alternate projectile and leaves the next trigger on the primary" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var primary = attack;
    primary.behaviors = &.{ .{ .alternate = 1 }, .{ .swap_every = 2 } };
    w.data.attacks = &.{ primary, attack };
    const cycle = &w.cycles[0];
    cycle.volley = 1;
    cycle.fraction = 1.25;
    try weapons.advance(cycle, &w, 0, .{ .id = host.id });
    try equal(2, w.shots.items.len);
    try equal(1, w.shots.items[0].attack);
    try equal(1, w.shots.items[1].attack);
    try equal(2, cycle.volley);
    w.tick += attack.period;
    w.clock += attack.period;
    try weapons.advance(cycle, &w, 0, .{ .id = host.id });
    try equal(3, w.shots.items.len);
    try equal(0, w.shots.items[2].attack);
}

test "falling projectiles expire before writing the contact height" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var a = attack;
    a.behaviors = &.{.{ .fall = .{ .duration = 2, .offset = 2, .expire = true } }};
    var shot = projectile.Shot{
        .id = 3,
        .weapon = 0,
        .attack = 0,
        .pos = .{},
        .dir = .{},
        .ttl = 200,
        .pierce = 1,
        .height = 250,
        .step = 0,
        .radius = 1,
        .origin = .{},
    };
    for (0..120) |_| flight.advance(&shot.motion, &shot, &w, &a);
    const airborne = shot.height;
    try expect(airborne > 2);
    flight.advance(&shot.motion, &shot, &w, &a);
    try equal(1, shot.ttl);
    try equal(airborne, shot.height);
    a.behaviors = &.{.{ .fall = .{ .duration = 2, .offset = 2, .expire = false } }};
    flight.advance(&shot.motion, &shot, &w, &a);
    try equal(2, shot.height);
}

test "a split projectile inherits scale only on its first travel turn" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var target = layer;
    target.radius = 5;
    var w = try setup(arena.allocator(), &.{target}, &.{});
    var child = attack;
    child.step = 0;
    child.behaviors = &.{.{ .size_growth = .{ 1, 10, 60 } }};
    w.data.attacks = &.{child};
    try (projectile.Emission{ .weapon = 0, .attack = 0, .pos = .{ .x = 8 } }).release(&w);
    try w.flush();
    const shot = &w.shots.items[0];
    shot.motion.size_base = 3;
    try w.collisions.beginFill(w.alloc, 1);
    w.collisions.add(0, host.pos, target.radius);
    try projectile.checkCollisions(shot, &w);
    try equal(1, w.bloons.items[0].hp);
    try projectile.travel(shot, &w);
    try equal(4, shot.radius);
    try projectile.checkCollisions(shot, &w);
    try equal(0, w.bloons.items[0].hp);
}

test "time scaled damage counts the emission frame and caps the multiplier" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var a = attack;
    a.behaviors = &.{.{ .damage_growth = .{ 1, 3, 0.75 } }};
    try equal(21, eval.damageAt(&a, &host, &w, 16, 26, null, false));
    try equal(22, eval.damageAt(&a, &host, &w, 16, 27, null, false));
    try equal(48, eval.damageAt(&a, &host, &w, 16, 200, null, false));
}

test "border rebound retains the crossing position until the next step" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var a = attack;
    a.behaviors = &.{.{ .border = false }};
    var shot = projectile.Shot{
        .id = 3,
        .weapon = 0,
        .attack = 0,
        .pos = .{ .x = 149 },
        .dir = .{ .x = 1 },
        .ttl = 30,
        .pierce = 1,
        .height = 0,
        .step = 3,
        .radius = 1,
        .origin = .{},
    };
    flight.advance(&shot.motion, &shot, &w, &a);
    try equal(152, shot.pos.x);
    try equal(-1, shot.dir.x);
    flight.advance(&shot.motion, &shot, &w, &a);
    try equal(149, shot.pos.x);
    a.behaviors = &.{ .{ .border = false }, .{ .screen_edge = true } };
    shot.dir.x = 1;
    flight.advance(&shot.motion, &shot, &w, &a);
    try equal(1, shot.ttl);
    try equal(1, shot.dir.x);
    shot.pos.x = 42;
    flight.advance(&shot.motion, &shot, &w, &a);
    try equal(42, shot.pos.x);
}

test "frozen remains require a layer transition and exclude the emitting victim" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var a = attack;
    a.behaviors = &.{.{ .sky = &.{.{ .remains = .{ .tags = 0, .states = &.{}, .popped = false, .patch = 1 } }} }};
    w.data.attacks = &.{ a, attack };
    w.bloons.items[0].hp = 2;
    w.bloons.items[0].pos = .{ .x = 9 };
    var shot = projectile.Shot{
        .id = 7,
        .weapon = 0,
        .attack = 0,
        .pos = .{},
        .dir = .{},
        .ttl = 2,
        .pierce = 2,
        .height = 0,
        .step = 0,
        .radius = 1,
        .origin = .{},
    };
    try damage.strike(&w, &shot, 0);
    try equal(0, w.created.items.len);
    try damage.strike(&w, &shot, 0);
    try equal(1, w.created.items.len);
    try equal(9, w.created.items[0].pos.x);
    try expect(w.created.items[0].hasHit(host.id));
}

test "overlapping lightning rods share a cooldown and exclude their own tower" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    const sky = @import("../towers/sky.zig");
    const original = w.data.weapons[0];
    var other = original;
    other.owner = 2;
    w.data.weapons = &.{ original, other };
    for (0..2) |_| try w.rods.append(w.alloc, .{
        .slot = 0,
        .pos = .{},
        .bolt = 0,
        .radius = 5,
        .interval = 30,
        .expiry = 200,
    });
    var shot = projectile.Shot{
        .id = 7,
        .weapon = 0,
        .attack = 0,
        .pos = .{},
        .dir = .{},
        .ttl = 2,
        .pierce = 1,
        .height = 0,
        .step = 0,
        .radius = 1,
        .origin = .{},
    };
    const victim = &w.bloons.items[0];
    try sky.discharge(&w, &shot, victim, 72);
    try equal(0, w.created.items.len);
    shot.weapon = 1;
    try sky.discharge(&w, &shot, victim, 72);
    try equal(1, w.created.items.len);
    w.clock = 129;
    try sky.discharge(&w, &shot, victim, 72);
    try equal(1, w.created.items.len);
    w.clock = 130;
    try sky.discharge(&w, &shot, victim, 72);
    try equal(2, w.created.items.len);
}

test "a newly inserted weapon runs after previously registered siblings" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const Weapon = @import("../catalog/catalog.zig").Weapon;
    var attacks = [_]model.Attack{ attack, attack };
    attacks[0].weapon_name = "A";
    attacks[1].weapon_name = "B";
    const old: []const Weapon = &.{ .{ .attack = 0 }, .{ .attack = 0 } };
    const next: []const Weapon = &.{ .{ .attack = 0 }, .{ .attack = 1 }, .{ .attack = 0 } };
    const upgraded = @import("process.zig").upgraded;
    const order = try upgraded(arena.allocator(), old, next, &attacks, &.{});
    try std.testing.expectEqualSlices(u32, &.{ 0, 2, 1 }, order);
    try std.testing.expectEqualSlices(u32, order, try upgraded(arena.allocator(), next, next, &attacks, order));
}

test "attack names disambiguate weapons that share a model name" {
    const Weapon = @import("../catalog/catalog.zig").Weapon;
    var attacks = [_]model.Attack{ attack, attack };
    attacks[0].weapon_name = "Weapon";
    attacks[1].weapon_name = "Weapon";
    attacks[0].attack_name = "Original";
    attacks[1].attack_name = "Inserted";
    const old: []const Weapon = &.{.{ .attack = 0 }};
    const next: []const Weapon = &.{ .{ .attack = 1 }, .{ .attack = 0 } };
    const upgraded = @import("process.zig").upgraded;
    const order = try upgraded(std.testing.allocator, old, next, &attacks, &.{});
    defer std.testing.allocator.free(order);
    try std.testing.expectEqualSlices(u32, &.{ 1, 0 }, order);
    try equal(0, (try upgraded(std.testing.allocator, next, next, &attacks, &.{})).len);
}

test "a point supplier respects explicit track priorities" {
    const rule = @import("../towers/supply.zig").Rules{
        .select = true,
        .point_only = true,
        .closest = true,
        .active = false,
        .fallback = false,
        .offset = 3,
    };
    try equal(model.Target.Track, rule.targeting(.Track));
    try equal(model.Target.SmartTrack, rule.targeting(.SmartTrack));
    try equal(model.Target.TargetSelectedPoint, rule.targeting(.First));
}

test "acid pool targeting fixes the ground point at the start of the windup" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var acid = attack;
    acid.reach = 50;
    acid.animation = 5;
    acid.behaviors = &.{.{ .supply = .{ .select = false, .point_only = false, .closest = false, .active = false, .fallback = true, .offset = 0 } }};
    w.data.attacks = &.{acid};
    w.bloons.items[0].pos = .{ .x = 20 };
    w.bloons.items[0].altitude = 27;
    const cycle = &w.cycles[0];
    try weapons.fireAs(cycle, &w, 0, null, w.data.weapons[0]);
    try expect(cycle.pending != null and cycle.pending.?.point != null);
    w.bloons.items[0].pos.x = 25;
    try equal(20, cycle.pending.?.point.?.pos.x);
    try equal(7, cycle.pending.?.point.?.height);
}

test "burst clocks can go negative and the final shot resets the normal reload" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var burst = attack;
    burst.burst = 2;
    burst.interval = 9;
    burst.period = 93;
    burst.animation = 6;
    w.data.attacks = &.{burst};
    const cycle = &w.cycles[0];
    w.clock = 39;
    try weapons.fireAs(cycle, &w, 0, .{ .id = 1 }, w.data.weapons[0]);
    w.tick += 6;
    w.clock += 6;
    try weapons.fireAs(cycle, &w, 0, null, w.data.weapons[0]);
    try equal(-39, w.fires.items[0].last);
    try equal(115, cycle.ready);
    w.tick += 9;
    w.clock += 9;
    try weapons.fireAs(cycle, &w, 0, .{ .id = 1 }, w.data.weapons[0]);
    w.tick += 6;
    w.clock += 6;
    try weapons.fireAs(cycle, &w, 0, null, w.data.weapons[0]);
    try equal(54, w.fires.items[1].last);
    try equal(208, cycle.ready);
}

test "ring damage uses height and still spends pierce on an excluded contact" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var ring = attack;
    ring.behaviors = &.{.{ .inner_ring = 0.5 }};
    w.data.attacks = &.{ring};
    var shot = projectile.Shot{
        .id = 1,
        .weapon = 0,
        .attack = 0,
        .pos = .{},
        .dir = .{},
        .ttl = 30,
        .pierce = 2,
        .height = 0,
        .step = 0,
        .radius = 10,
        .origin = .{},
    };
    try damage.strike(&w, &shot, 0);
    try equal(1, shot.pierce);
    try equal(1, w.bloons.items[0].hp);
    shot.height = 6;
    shot.id = 2;
    shot.hits.clearRetainingCapacity();
    try damage.strike(&w, &shot, 0);
    try equal(0, w.bloons.items[0].hp);
}

test "freeplay changes recursive leak independently of scaled health" {
    const schedule = @import("schedule.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var layers: [5]model.Layer = @splat(layer);
    var info: [5]schedule.LayerInfo = @splat(.{ .name = "", .base = "", .fixed = false, .ceramic = false, .fixed_leak = false, .leak_part = 1, .bonus = 0, .test_bloon = false });
    const order = [_]u32{ 0, 1, 2, 3, 4 };
    layers[0].leak = 7;
    layers[1].leak = 39;
    layers[2].leak = 47;
    layers[2].children = &.{ 0, 1 };
    layers[3].hp = 10;
    layers[3].leak = 104;
    layers[3].children = &.{ 2, 2 };
    info[3].ceramic = true;
    layers[4].moab = true;
    layers[4].hp = 200;
    layers[4].leak = 616;
    layers[4].children = &.{ 3, 3, 3, 3 };
    info[4].leak_part = 200;
    const original = try schedule.scale(arena.allocator(), &layers, &info, &order, 0, 80);
    for ([_]u32{ 81, 141, 500 }) |round| {
        const scaled = try schedule.scale(arena.allocator(), &layers, &info, &order, 0, round);
        try equal(8, scaled[2].leak);
        try equal(65, scaled[3].leak);
        try equal(60, scaled[3].hp);
        try equal(460, scaled[4].leak);
        try expect(scaled[4].hp > 200);
    }
    try equal(616, original[4].leak);
    try equal(2, original[3].children.len);
}

test "a filtered MOAB stun expires before movement on its last tick" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var stun = status.grow_block;
    stun.kind = .SlowForBloonModel;
    stun.name = "Slow:MoabPressStun";
    stun.speed = 0;
    stun.frames = 15;
    stun.block_growth = false;
    var bfb = layer;
    bfb.moab = true;
    bfb.kind = .Bfb;
    var w = try setup(arena.allocator(), &.{bfb}, &.{stun});
    w.cycles[0].ready = 1000;
    try status.attach(&w, &w.bloons.items[0], 0, 0, 0);
    for (0..14) |_| try rounds.advance(&w);
    try equal(20, w.bloons.items[0].distance);
    try rounds.advance(&w);
    try equal(21, w.bloons.items[0].distance);
    try equal(0, w.bloons.items[0].effects.len);
}

test "a blocked slow keeps its deadline but only modifies a susceptible layer" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var slow = status.grow_block;
    slow.kind = .SlowModel;
    slow.name = "Stun:Shockwave";
    slow.speed = 0;
    slow.frames = 12;
    slow.adjustments = &.{.{ .tags = 1, .speed = 1, .duration = 1, .override = 0, .invert = false, .reset = false, .prevent = true }};
    var resistant = layer;
    resistant.tags = 1;
    var w = try setup(arena.allocator(), &.{ resistant, layer }, &.{slow});
    const b = &w.bloons.items[0];
    try status.attach(&w, b, 0, 0, 0);
    try expect(status.has(b, &w, "Stun"));
    try expect(!status.hasKey(b, &w, "Stun"));
    try equal(null, b.speed);
    b.layer = 1;
    try status.degrade(&w, b, false, false);
    try expect(status.hasKey(b, &w, "Stun"));
    try equal(0, b.speed.?);
    try status.update(&w, 0, 12, .before_move);
    try equal(null, b.speed);
}

test "pin removes the first matching timer in priority order, leaving the other deadline" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var pin = status.grow_block;
    pin.kind = .SlowOnPopModel;
    pin.name = "Stun:Weak";
    pin.frames = 60;
    pin.speed = 0;
    pin.layers = 2;
    pin.unique = true;
    var foam = pin;
    foam.kind = .SlowModel;
    foam.name = "Slow";
    foam.speed = 0.5;
    foam.layers = 0;
    for ([_]bool{ false, true }) |with_foam| {
        var w = try setup(arena.allocator(), &.{layer}, &.{ pin, foam });
        const b = &w.bloons.items[0];
        if (with_foam) try status.attach(&w, b, 1, 0, 0);
        for ([_]u32{ 0, 10 }) |now| {
            b.elapsed = now;
            try status.attach(&w, b, 0, 0, 0);
            try status.degrade(&w, b, false, false);
        }
        try equal(1, b.effects[0].layers);
        try equal(@as(u32, if (with_foam) 70 else 60), b.effects[0].expires);
        try status.update(&w, 0, 60, .before_move);
        try equal(with_foam, b.speed != null);
    }
}

test "a sentry destroyed before settlement loses staged cash and later shots pay directly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_]u32{ 99, 100, 101 }) |expiry| {
        var w = try setup(arena.allocator(), &.{layer}, &.{});
        if (expiry >= w.tick) try w.sentries.append(w.alloc, .{
            .id = 7,
            .slot = 0,
            .spawner = 0,
            .choice = 0,
            .pos = .{},
            .height = 0,
            .mode = .First,
            .expires = expiry,
        });
        w.economy.staging = true;
        var shot = projectile.Shot{ .id = 8, .sentry = 7, .weapon = 0, .attack = 0, .pos = .{}, .dir = .{}, .ttl = 1, .pierce = 1, .height = 0, .step = 0, .radius = 1, .origin = .{} };
        try damage.degrade(&w, &shot, 0, 0, 0, 1, &.{});
        try equal(@as(f64, if (expiry < w.tick) 1 else 0), w.cash);
        w.economy.settle(&w);
        try equal(@as(f64, if (expiry == w.tick) 0 else 1), w.cash);
    }
}

test "trance suspends path movement immediately and starts orbiting on the next turn" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const trance = @import("../towers/heroes/trance.zig");
    const rule = trance.Rule{ .speed = 3, .moab = 1, .duration = 10, .cooldown = 5, .radius = 20, .cap = 0, .immune = 0 };
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var caster = attack;
    caster.behaviors = &.{.{ .trance = rule }};
    w.data.attacks = &.{caster};
    w.cycles[0].ready = 1000;
    w.bloons.items[0].pos = .{ .y = 10 };
    var shot = projectile.Shot{ .id = 1, .weapon = 0, .attack = 0, .pos = .{}, .dir = .{}, .ttl = 1, .pierce = 1, .height = 0, .step = 0, .radius = 1, .origin = .{} };
    w.process_list.lock();
    try trance.collide(&w, &shot, 0, rule);
    try expect(try bloon.move(&w.bloons.items[0], &w));
    try equal(20, w.bloons.items[0].distance);
    try equal(10, w.bloons.items[0].pos.y);
    try w.process_list.unlock();
    try rounds.advance(&w);
    try equal(13, w.bloons.items[0].pos.y);
    try equal(1, w.bloons.items[0].trance.?.age);
}

test "a reveal cannot change the previous path snapshot during the collision pass" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var hidden = layer;
    hidden.camo = true;
    hidden.radius = 5;
    var w = try setup(arena.allocator(), &.{ hidden, layer }, &.{});
    try w.collisions.beginFill(w.alloc, 1);
    try w.targets.begin(Bloon, model.Layer, w.bloons.items, w.factoryOrder(), w.data.layers, w.data.paths, &.{}, w.alloc, &w.collisions);
    try expect(w.targets.only_camo);
    w.bloons.items[0].layer = 1;
    var shot = projectile.Shot{ .id = 1, .weapon = 0, .attack = 0, .pos = w.bloons.items[0].pos, .dir = .{}, .ttl = 2, .pierce = 1, .height = 0, .step = 0, .radius = 1, .origin = .{} };
    try projectile.checkCollisions(&shot, &w);
    try equal(1, w.bloons.items[0].hp);
    try w.targets.begin(Bloon, model.Layer, w.bloons.items, w.factoryOrder(), w.data.layers, w.data.paths, &.{}, w.alloc, null);
    try expect(!w.targets.only_camo);
    w.tick += 1;
    try projectile.checkCollisions(&shot, &w);
    try equal(0, w.bloons.items[0].hp);
}

test "shockwave consumes the application tick before the first movement" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var shockwave = status.grow_block;
    shockwave.kind = .SlowModel;
    shockwave.name = "Stun:Shockwave";
    shockwave.speed = 0;
    shockwave.frames = 45;
    shockwave.block_growth = false;
    shockwave.adjustments = &.{.{ .tags = 1, .speed = 1, .duration = 1, .override = 12, .invert = false, .reset = false, .prevent = false }};
    var ddt = layer;
    ddt.tags = 1;
    ddt.moab = true;
    ddt.kind = .Ddt;
    var w = try setup(arena.allocator(), &.{ddt}, &.{shockwave});
    w.cycles[0].ready = 1000;
    try status.attach(&w, &w.bloons.items[0], 0, 0, 0);
    for (0..11) |_| {
        try rounds.advance(&w);
        try equal(20, w.bloons.items[0].distance);
    }
    try rounds.advance(&w);
    try equal(21, w.bloons.items[0].distance);
    try equal(0, w.bloons.items[0].effects.len);
}

test "CryoIce uses absolute blimp speed and distinct mutation IDs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var freeze = status.grow_block;
    freeze.kind = .FreezeModel;
    freeze.name = "CryoIce:Regular:Freeze";
    freeze.speed = 0;
    freeze.moabs = true;
    freeze.frames = 90;
    var blimp = layer;
    blimp.moab = true;
    blimp.speed = 48;
    blimp.kind = .Moab;
    var w = try setup(arena.allocator(), &.{blimp}, &.{freeze});
    const b = &w.bloons.items[0];
    try status.attach(&w, b, 0, 0, 0);
    try equal(5, b.speed.?);
    try expect(b.frozen and status.has(b, &w, "CryoIce"));
    try expect(!status.has(b, &w, "Ice"));
    try expect(status.hasKey(b, &w, "Ice"));
    try expect(!status.hasKey(b, &w, "ice"));
    try expect(!status.hasKey(b, &w, ""));
    try status.update(&w, 0, 89, .before_move);
    try expect(b.frozen);
    try status.update(&w, 0, 90, .before_move);
    try expect(!b.frozen and b.speed == null);
    blimp.kind = .Bad;
    blimp.bad = true;
    var bad = try setup(arena.allocator(), &.{blimp}, &.{freeze});
    try status.attach(&bad, &bad.bloons.items[0], 0, 0, 0);
    try equal(0, bad.bloons.items[0].effects.len);
}

test "non-cascading shard freezes keep independent timers across a chill" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var freeze = status.grow_block;
    freeze.kind = .FreezeModel;
    freeze.name = "IceShardFreeze";
    freeze.speed = 0;
    freeze.moabs = true;
    freeze.frames = 180;
    var chilled = freeze;
    chilled.kind = .ChilledModel;
    chilled.name = "ChilledSlow";
    chilled.speed = 0.9;
    var blimp = layer;
    blimp.moab = true;
    blimp.speed = 48;
    blimp.kind = .Bfb;
    var w = try setup(arena.allocator(), &.{blimp}, &.{ freeze, chilled });
    const victim = &w.bloons.items[0];
    try status.attach(&w, victim, 0, 0, 0);
    victim.elapsed = 10;
    try status.attach(&w, victim, 1, 0, 0);
    try status.attach(&w, victim, 0, 0, 0);
    try equal(3, victim.effects.len);
    try equal(5, victim.speed.?);
    try status.update(&w, 0, 180, .before_move);
    try equal(2, victim.effects.len);
    try expect(victim.frozen);
    try status.update(&w, 0, 190, .before_move);
    try expect(!victim.frozen);
}

test "a split places siblings on their own bend and writes the shared collision group" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var layers = [_]model.Layer{ layer, layer, layer };
    layers[0].children = &.{ 1, 2 };
    for (layers[1..]) |*child| {
        child.moab = true;
        child.circles = &.{.{ 0, 6, 14 }};
        child.collision_axis = 1;
    }
    var w = try setup(arena.allocator(), &layers, &.{});
    var path = w.data.paths[0];
    path.bends = &.{ 0, 15 };
    path.angles = &.{ 90, 0 };
    w.data.paths = &.{path};
    w.bloons.items[0].orient(30);
    try weapons.fireAs(&w.cycles[0], &w, 0, .{ .id = 1 }, w.data.weapons[0]);
    try damage.degrade(&w, null, 0, 0, 0, 1, &.{});
    try equal(30, w.bloons.items[0].rotation);
    try equal(90, w.bloons.items[1].rotation);
    try equal(w.bloons.items[1].axis, w.collisionAxis(1).*);
    try equal(w.shots.items[0].id, w.process_list.active.items[1].shot);
    try equal(w.bloons.items[1].id, w.process_list.active.items[2].bloon);
}

test "paired hands assign First and Strong by side and turn from the previous off-hand aim" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var strong = layer;
    strong.danger = 2;
    var w = try setup(arena.allocator(), &.{ layer, strong }, &.{});
    var off = attack;
    off.attack_name = "AttackModel_OffHandAttack_";
    w.data.attacks = &.{ attack, off };
    var pair = [_]model.Weapon{ w.data.weapons[0], w.data.weapons[0] };
    pair[0].controller = true;
    pair[1].attack = 1;
    pair[1].slot = 1;
    w.data.weapons = &pair;
    w.data.firing = 2;
    var cycles = [_]weapons.Cycle{ w.cycles[0], w.cycles[0] };
    w.cycles = &cycles;
    w.bloons.items[0].pos.y = 5;
    try w.addBloon(.{ .id = 2, .path = 0, .layer = 1, .hp = 1, .pos = .{ .x = -5 }, .distance = 10 });
    try weapons.advance(&cycles[0], &w, 0, null);
    try weapons.advance(&cycles[1], &w, 1, null);
    try equal(2, w.shots.items[0].target);
    try equal(1, w.shots.items[1].target);
    w.tick += attack.period;
    w.bloons.items[1].pos.x = 5;
    try weapons.advance(&cycles[0], &w, 0, null);
    try weapons.advance(&cycles[1], &w, 1, null);
    try equal(1, w.shots.items[2].target);
    try equal(2, w.shots.items[3].target);
    try equal(0, cycles[1].heading);
}

test "extra fractional emissions share the critical payload and counter" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var a = attack;
    a.rate = 0.045;
    a.behaviors = &.{.{ .rules = &.{ .critical = .{ .lower = 2, .upper = 2, .payload = 1 } } }};
    w.data.attacks = &.{ a, attack };
    const cycle = &w.cycles[0];
    cycle.fraction = 0.95;
    cycle.timing.attempts = 1;
    cycle.timing.next_critical = 2;
    const draws = w.rng.draws;
    try weapons.fireAs(cycle, &w, 0, .{ .id = 1 }, w.data.weapons[0]);
    try equal(2, w.shots.items.len);
    for (w.shots.items) |shot| try equal(1, shot.attack);
    try equal(2, cycle.timing.attempts);
    try equal(draws, w.rng.draws);
}

test "the last brew charge buffs the projectile and expires before fire observation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var boosted = attack;
    boosted.period = 24;
    boosted.missed_rate = 0.5;
    w.cycles[0].fraction = 0.75;
    boosted.pierce = 3;
    w.data.attacks = &.{ attack, boosted };
    var allies = [_]@import("../towers/mixture.zig").Ally{.{
        .owner = 1,
        .pos = .{},
        .height = 0,
        .shop = 0,
        .armed = true,
        .accepts_acid = true,
        .state = .{ .brew = 1, .level = 1, .duration = 20, .acid = 3 },
    }};
    w.data.allies = &allies;
    var weapon = w.data.weapons[0];
    weapon.recipient = 0;
    weapon.variants = .{ 0, 0, 1, 1, 1, 1, 0, 1, 1 };
    try weapons.fireAs(&w.cycles[0], &w, 0, .{ .id = 1 }, weapon);
    try equal(2, w.shots.items.len);
    try equal(2, allies[0].state.acid);
    try equal(3, w.shots.items[0].pierce);
    try equal(30, w.fires.items[0].rate);
    try equal(w.clock, w.fires.items[0].last);
    try equal(0, allies[0].state.level);
}

test "flagship support cannot shorten a live reload below WeaponRateMin" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var pulse = attack;
    pulse.rate = 0.28;
    pulse.period = 17;
    pulse.behaviors = &.{.{ .rules = &.{ .minimum = 0.28 } }};
    var bank = variants.Bank{};
    const base = [_]model.Attack{pulse};
    const id = try bank.derive(w.alloc, &base, 0, .{}, &.{.{ .kind = .rate, .value = 0.8 }});
    const buffed = bank.get(&base, id);
    try expect(buffed.rate < pulse.rate);
    w.data.attacks = &.{buffed.*};
    w.cycles[0].ready = 18;
    w.cycles[0].last_period = 17;
    weapons.refreshRate(&w.cycles[0], &w, w.data.weapons[0]);
    try equal(18, w.cycles[0].ready);
}

test "a damage stack changes an active reload after this tick's weapon decision" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var a = attack;
    a.reach = 80;
    a.rate = 0.5;
    a.behaviors = &.{.{ .rules = &.{ .life_rate = .{ 1, 1, 0 } } }};
    w.data.attacks = &.{a};
    var weapon = w.data.weapons[0];
    weapon.controller = true;
    weapon.momentum = 0;
    w.data.weapons = &.{weapon};
    var shared = [_]@import("../towers/timing.zig").Momentum{.{
        .threshold = 10,
        .increase = 1,
        .limit = 1,
        .timeout = 3,
        .cap = 0,
        .amount = 0,
        .pending = 0,
        .quiet = 0,
        .stacks = 0,
    }};
    w.momentum = &shared;
    const c = &w.cycles[0];
    c.timing.loss_origin = 2;
    w.lives = 2;
    c.ready = 116;
    c.last_period = 30;
    shared[0].hit(10);
    try rounds.advance(&w);
    try equal(0, w.fires.items.len);
    try equal(101, c.ready);
    try rounds.advance(&w);
    try equal(1, w.fires.items.len);
    try equal(117, c.ready);
    w.lives = 1;
    try rounds.advance(&w);
    try equal(117, c.ready);
    try rounds.advance(&w);
    try equal(0, shared[0].amount);
    try equal(1, shared[0].stacks);
    try rounds.advance(&w);
    try equal(0, shared[0].stacks);
    try equal(117, c.ready);
}

test "weapon windup remembers active time and random rate shifts one reload with one draw" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var delayed = attack;
    delayed.animation = 6;
    delayed.behaviors = &.{.{ .random_rate = 19 }};
    w.data.attacks = &.{delayed};
    w.tick = 11516;
    w.clock = 8722;
    w.rng = .init(42);
    var expected = w.rng;
    const extra: u32 = @intFromFloat(expected.double() * 19);
    const cycle = &w.cycles[0];
    try weapons.fireAs(cycle, &w, 0, .{ .id = 1 }, w.data.weapons[0]);
    try equal(0, w.fires.items.len);
    try equal(8722, cycle.last_emission);
    w.tick += 6;
    w.clock += 6;
    try weapons.fireAs(cycle, &w, 0, null, w.data.weapons[0]);
    try equal(1, w.fires.items.len);
    try equal(8722 + extra, w.fires.items[0].last);
    try equal(-1, w.fires.items[0].started);
    try equal(11516 + delayed.period + extra, cycle.ready);
    try equal(expected.next(), w.rng.next());
}

test "emission uses the new model offset before a split target has moved" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    w.bloons.items[0].altitude = 120;
    var weapon = w.data.weapons[0];
    weapon.height = 7;
    try weapons.fireAs(&w.cycles[0], &w, 0, .{ .id = 1 }, weapon);
    try w.flush();
    try equal(1, w.shots.items.len);
    try equal(100, w.shots.items[0].height);
}

test "track targets use the segment height above an elevated path" {
    var list = @import("../towers/supply.zig").Segments{
        .paths = &.{.{ .length = 7, .spawn = 0, .leak = 7, .segments = &.{.{ 0, 0, 1, 0, 7 }} }},
        .caches = &.{.{ .count = 1, .height_count = 1, .heights = &.{6}, .points = &.{.{ .x = 3.5 }} }},
        .origin = .{},
        .reach = 10,
    };
    const target = list.next().?;
    try equal(3.5, target.pos.x);
    try equal(8, target.height);
}

test "angle filter lifetime does not refresh a secondary dart's pierce" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Node = @import("../ingest/json.zig").Node;
    const travel = @import("../ingest/travel.zig");
    const cases = [_]struct { json: []const u8, view: u32, pierce: u32 }{
        .{ .json = "{\"view\":90,\"refresh\":6,\"behaviors\":[\"DamageModel\"]}", .view = 6, .pierce = 0 },
        .{ .json = "{\"view\":90,\"viewRefresh\":6}", .view = 6, .pierce = 0 },
        .{ .json = "{\"view\":90,\"viewRefresh\":6,\"refresh\":12,\"behaviors\":[\"RefreshPierceModel\"]}", .view = 6, .pierce = 12 },
        .{ .json = "{\"refresh\":12}", .view = 0, .pierce = 12 },
    };
    for (cases) |case| {
        var dart = attack;
        var slots = model.AttackBehavior.Builder{};
        try travel.apply(a, try Node.parse(a, case.json), &dart, &slots);
        dart.behaviors = try model.AttackBehavior.build(&slots, a);
        try equal(case.view, dart.value(.view_refresh));
        try equal(case.pierce, dart.refresh);
    }
}

test "parallel volleys start on the right and apply both longitudinal offsets" {
    const offset = @import("../combat/emission.zig").parallelOffset;
    const spread = [3]f32{ -1.5, 3, 1 };
    const first = offset(.{ .y = 1 }, spread, 2, 0);
    const last = offset(.{ .y = 1 }, spread, 2, 1);
    try equal(@as(f32, 1.5), first.x);
    try equal(@as(f32, -1.5), last.x);
    try equal(@as(f32, -2), first.y);
    try equal(@as(f32, 0), offset(.{ .y = 1 }, .{ 0, 0, 0 }, 1, 0).x);
}

test "exhaust pierce enables the collision clock before landing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var a = attack;
    a.collision_interval = 5;
    a.behaviors = &.{.{ .arrival = .{
        .samples = &.{ 0, 1 },
        .collide = false,
        .time = 0.03,
        .speed = 0,
        .expire = false,
        .follow = false,
        .rotate = false,
    } }};
    a.triggers = &.{.{
        .kind = .exhaust_pierce,
        .child = 1,
        .at_bloon = false,
        .pass_hits = false,
        .every = 1,
        .count = 2,
        .cooldown = 2,
        .rotation = false,
        .pierce_fraction = 0,
        .duration_fraction = 0,
        .target_position = false,
    }};
    w.data.attacks = &.{ a, attack };
    try (projectile.Emission{ .weapon = 0, .attack = 0, .pos = .{} }).release(&w);
    try w.flush();
    const shot = &w.shots.items[0];
    shot.motion.duration = a.get(.arrival).?.time;
    try w.collisions.beginFill(w.alloc, 0);
    try projectile.checkCollisions(shot, &w);
    try equal(0, shot.last_collision_check);
    try projectile.travel(shot, &w);
    try expect(!shot.motion.landed);
    w.tick += 1;
    try projectile.checkCollisions(shot, &w);
    try equal(w.tick, shot.last_collision_check);
    try projectile.travel(shot, &w);
    try expect(shot.motion.landed);
    w.tick += 1;
    try projectile.checkCollisions(shot, &w);
    try equal(w.tick - 1, shot.last_collision_check);
}

test "straight shots age before expiry and a nearest search retains the first valid tie" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var shot = projectile.Shot{
        .straight = projectile.straightFlight(&attack),
        .id = 3,
        .weapon = 0,
        .attack = 0,
        .pos = .{},
        .origin = .{},
        .dir = .{ .x = 1 },
        .ttl = 2,
        .pierce = 1,
        .height = 0,
        .step = 3,
        .radius = 1,
    };
    for (0..2) |_| {
        try projectile.checkCollisions(&shot, &w);
        try expect(shot.travel_due);
        try projectile.travel(&shot, &w);
        try equal(3, shot.pos.x);
    }
    try equal(0, shot.ttl);
    try equal(2, shot.elapsed);
    try shot.remember(w.alloc, host.id);
    for ([_]f32{ 7, -1 }, 2..) |x, id| {
        var other = host;
        other.id = @intCast(id);
        other.pos.x = x;
        try w.addBloon(other);
    }
    const bounce = flight.Bounce{ .distance = 10, .minimum = 0, .limit = 1, .delay = 0, .expire = false };
    try equal(@as(?usize, 1), flight.select(bounce, &shot, &w, false));
}

test "refresh and collision history reset on the projectile turn at the interval" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var a = attack;
    a.pierce = 25;
    a.refresh = 6;
    a.clear = 6;
    w.data.attacks = &.{a};
    var shot = projectile.Shot{
        .id = 3,
        .weapon = 0,
        .attack = 0,
        .pos = .{},
        .dir = .{},
        .elapsed = 4,
        .ttl = 10,
        .pierce = 24,
        .height = 0,
        .step = 0,
        .radius = 1,
        .origin = .{},
    };
    try shot.remember(w.alloc, host.id);
    try projectile.travel(&shot, &w);
    try equal(24, shot.pierce);
    try expect(shot.hasHit(host.id));
    try projectile.travel(&shot, &w);
    try equal(25, shot.pierce);
    try expect(!shot.hasHit(host.id));
}

test "Instant wrappers preserve circle offsets and sample fixed targets once" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var attacks = [_]model.Attack{attack};
    w.data.attacks = &attacks;
    const a = &attacks[0];
    a.at_target = true;
    a.collidable = false;
    a.behaviors = &.{.{ .instant_position = .{ .fixed = false, .expire = false, .ignore_z = false } }};
    var missile = projectile.Shot{
        .id = 3,
        .weapon = 0,
        .attack = 0,
        .target = host.id,
        .pos = .{},
        .dir = .{},
        .ttl = 30,
        .pierce = 1,
        .height = 7,
        .step = 0,
        .radius = 1,
        .origin = .{},
        .motion = .{ .offset = .{ .x = 3 } },
    };
    var fixed = missile;
    w.bloons.items[0].pos.x = 10;
    try projectile.travel(&missile, &w);
    try equal(13, missile.pos.x);
    w.bloons.items[0].pos.x = 11;
    try projectile.travel(&missile, &w);
    try equal(14, missile.pos.x);
    a.behaviors = &.{.{ .instant_position = .{ .fixed = true, .expire = true, .ignore_z = true } }};
    try projectile.travel(&fixed, &w);
    try equal(14, fixed.pos.x);
    try equal(7, fixed.height);
    w.bloons.items[0].pos.x = 15;
    try projectile.travel(&fixed, &w);
    try equal(14, fixed.pos.x);
    w.bloons.items[0].hp = 0;
    a.behaviors = &.{.{ .instant_position = .{ .fixed = false, .expire = false, .ignore_z = false } }};
    try projectile.travel(&missile, &w);
    // Instant.Process (fe79d0) restores the last live center without the circle offset.
    try equal(11, missile.pos.x);
    a.behaviors = &.{.{ .instant_position = .{ .fixed = false, .expire = true, .ignore_z = false } }};
    try projectile.travel(&missile, &w);
    try equal(0, missile.ttl);
}

test "delayed Instant retargets after movement and keeps a vanished endpoint" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var a = attack;
    a.instant = true;
    a.at_target = true;
    a.only_target = true;
    a.behaviors = &.{.{ .bounce = .{ .distance = 40, .minimum = 0, .limit = 4, .delay = 6, .expire = true } }};
    w.data.attacks = &.{a};
    w.bloons.items[0].pos = .{ .x = 20 };
    try w.brackets.append(w.alloc, .{ .path = 0, .distance = 20 });
    var shot = projectile.Shot{
        .id = 3,
        .weapon = 0,
        .attack = 0,
        .pos = .{},
        .dir = .{},
        .ttl = 30,
        .pierce = 4,
        .height = 0,
        .step = 0,
        .radius = 1,
        .origin = .{},
        .motion = .{ .bounce_due = w.tick + 1 },
    };
    try projectile.travel(&shot, &w);
    try equal(0, shot.target);
    w.tick += 1;
    try projectile.travel(&shot, &w);
    try equal(host.id, shot.target);
    try equal(0, shot.pos.x);
    try equal(1, w.bloons.items[0].hp);
    w.bloons.items[0].hp = 0;
    w.bloons.items[0].pos.x = 30;
    try projectile.travel(&shot, &w);
    try equal(20, shot.pos.x);
}

test "an icicle stripped before its first travel turn is absent at frame end" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{status.grow_block});
    w.cycles[0].ready = 150;
    // The host survives on a new layer without the original effect.
    try w.queueShot(.{
        .id = 3,
        .weapon = 0,
        .attack = 0,
        .pos = .{},
        .dir = .{},
        .ttl = 90,
        .pierce = 6,
        .height = 0,
        .step = 0,
        .radius = 1,
        .origin = .{},
        .carrier = .{ .host = host.id, .spec = 0, .start = 0 },
    });
    try rounds.advance(&w);
    try equal(1, w.bloons.items.len);
    try equal(0, w.shots.items.len);
}

test "fractional instant volleys start on the selected blimp circle" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var instant = attack;
    instant.instant = true;
    instant.only_target = true;
    instant.missed_rate = 0.5;
    w.data.attacks = &.{instant};
    w.cycles[0].fraction = 0.75;
    w.bloons.items[0].pos = .{ .x = 10 };
    try weapons.fireAs(&w.cycles[0], &w, 0, .{ .id = 1, .offset = .{ .x = -4, .y = 2 } }, w.data.weapons[0]);
    try equal(1, w.shots.items.len);
    try equal(6, w.shots.items[0].pos.x);
    try equal(2, w.shots.items[0].pos.y);
}

test "surplus instant projectiles keep their age and never acquire an unrelated target" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var a = attack;
    a.instant = true;
    a.only_target = true;
    a.lifetime = 6;
    w.data.attacks = &.{a};
    var shot = projectile.Shot{
        .id = 3,
        .weapon = 0,
        .attack = 0,
        .pos = .{},
        .dir = .{},
        .ttl = a.lifetime,
        .pierce = 1,
        .height = 0,
        .step = 0,
        .radius = 1,
        .origin = .{},
    };
    try expect(!projectile.allows(&shot, &w, &host, &a));
    shot.target = host.id;
    try expect(projectile.allows(&shot, &w, &host, &a));
    shot.target = 99;
    try expect(!projectile.allows(&shot, &w, &host, &a));
    try w.addShot(shot);
    try w.flush();
    w.cycles[0].ready = 150;
    for (1..6) |elapsed| {
        try rounds.advance(&w);
        try equal(1, w.shots.items.len);
        try equal(6 - elapsed, w.shots.items[0].ttl);
    }
    try rounds.advance(&w);
    try equal(0, w.shots.items.len);
    try equal(1, w.bloons.items[0].hp);
}

test "contact emission uses the victim transform and falls back to the parent without a victim" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var parent = attack;
    parent.triggers = &.{.{
        .kind = .contact,
        .child = 1,
        .at_bloon = true,
        .pass_hits = false,
        .every = 1,
        .count = 2,
        .cooldown = 0,
        .rotation = false,
        .pierce_fraction = 0,
        .duration_fraction = 0,
        .target_position = false,
    }};
    w.data.attacks = &.{ parent, attack };
    var shot = projectile.Shot{
        .id = 3,
        .weapon = 0,
        .attack = 0,
        .pos = .{ .x = 5 },
        .dir = .{},
        .ttl = 1,
        .pierce = 1,
        .height = 8,
        .step = 0,
        .radius = 1,
        .origin = .{},
    };
    var victim = host;
    victim.altitude = 120;
    try projectile.trigger(&shot, &w, .contact, victim, true);
    try projectile.trigger(&shot, &w, .contact, null, false);
    try w.flush();
    try equal(2, w.shots.items.len);
    try equal(victim.pos, w.shots.items[0].pos);
    try equal(120, w.shots.items[0].height);
    try equal(shot.pos, w.shots.items[1].pos);
    try equal(8, w.shots.items[1].height);
}

test "homing replaces the airburst target and a map hit skips exhaustion" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var parent = attack;
    parent.triggers = &.{.{
        .kind = .exhaust_fraction,
        .child = 1,
        .at_bloon = false,
        .pass_hits = false,
        .every = 1,
        .count = 1,
        .cooldown = 0,
        .rotation = false,
        .pierce_fraction = 1,
        .duration_fraction = -1,
        .target_position = false,
    }};
    w.data.attacks = &.{ parent, attack };
    var shot = projectile.Shot{
        .id = 3,
        .weapon = 0,
        .attack = 0,
        .pos = .{},
        .origin = .{},
        .dir = .{ .y = 1 },
        .ttl = 20,
        .pierce = 1,
        .height = 40,
        .step = 1,
        .radius = 1,
        .elapsed = 5,
        .target = 2,
        .motion = .{ .emission_target = .{ .id = 2, .last_z = 160, .offset = 20 } },
    };
    // An airburst with a dead target must not bind to the surviving host.
    var bound = attack;
    bound.behaviors = &.{.{ .bound = true }};
    w.data.attacks = &.{ parent, bound };
    var lost = shot;
    try projectile.trigger(&lost, &w, .exhaust, null, false);
    try w.flush();
    try equal(2, w.shots.items[0].target);
    try std.testing.expect(!w.shots.items[0].motion.allow_first);
    w.shots.clearRetainingCapacity();
    w.data.attacks = &.{ parent, attack };
    w.bloons.items[0].altitude = 60;
    flight.process(.{ .distance = 50 }, &w, &shot, &.{.{ .path = 0, .distance = 20 }});
    try equal(host.id, shot.motion.emission_target.id);
    try equal(60, shot.motion.emission_target.last_z);
    w.data.terrain.circles = &.{.{ 0, 0, 41, 5 }};
    w.blockers = try .blockers(w.alloc, w.data.terrain.circles);
    try w.collisions.beginFill(w.alloc, 0);
    try projectile.checkCollisions(&shot, &w);
    try equal(0, shot.ttl);
    try w.flush();
    try equal(0, w.shots.items.len);
}

test "a segment starts at path heading then turns at controller speed after the intro" {
    const serpent = @import("../boss/serpent.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var segment = layer;
    segment.step = 0;
    segment.circles = &.{.{ 0, 6, 14 }};
    segment.collision_axis = 1;
    var w = try setup(arena.allocator(), &.{ layer, segment }, &.{});
    var path = w.data.paths[0];
    path.bends = &.{ 0, 30 };
    path.angles = &.{ 90, 0 };
    w.data.paths = &.{path};
    const q = std.mem.zeroes(@import("../boss/spec.zig").Serpent);
    w.data.encounters = &.{ .{ .behavior = .{ .Diamondback = q }, .tier = 1, .elite = true }, .{ .behavior = .DiamondbackHead, .tier = 1, .elite = true } };
    try w.boss.actors.append(w.alloc, .{ .id = 1, .rule = 0, .maximum = 1, .lowest = 1, .started = w.clock - 1 });
    try w.boss.actors.append(w.alloc, .{ .id = 2, .rule = 1, .parent = 0, .maximum = 1, .lowest = 1, .started = w.clock });
    try w.addBloon(.{ .id = 2, .encounter = 1, .path = 0, .layer = 1, .hp = 1, .pos = .{}, .distance = 20 });
    const b = &w.bloons.items[0];
    const head = &w.bloons.items[1];
    b.encounter = 0;
    b.landing = w.clock + 2;
    const s = &w.boss.actors.items[0];
    try serpent.advance(&w, b, s, q);
    try expect(head.invulnerable);
    try equal(90, head.rotation);
    w.clock += 1;
    b.distance = 31;
    try serpent.advance(&w, b, s, q);
    try expect(!head.invulnerable);
    try equal(45, head.rotation);
    try equal(head.axis, w.collisionAxis(1).*);
}

test "a skull pauses the boss for the attack animation only" {
    const runtime = @import("../boss/runtime.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    w.data.encounters = &.{.{ .behavior = .Bloonarius, .tier = 1, .elite = true, .skulls = &.{0.5} }};
    try w.boss.actors.append(w.alloc, .{ .id = 1, .rule = 0, .maximum = 100, .lowest = 100, .started = 0 });
    const b = &w.bloons.items[0];
    const s = &w.boss.actors.items[0];
    b.encounter = 0;
    b.hp = 100;
    try equal(50, try runtime.thresholds(&w, b, s, 50));
    w.clock += 148;
    try runtime.afterMove(&w, b);
    try equal(0, s.speed);
    w.clock += 1;
    try runtime.afterMove(&w, b);
    try equal(1, s.speed);
}

test "a thrown sibling draws a new destination and releases within three steps" {
    const portal = @import("../boss/portal.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var q = std.mem.zeroes(@import("../boss/spec.zig").Portal);
    q.throw_min = 5;
    q.throw_max = 5;
    w.data.encounters = &.{.{ .behavior = .{ .Phayze = q }, .tier = 1, .elite = true }};
    try w.boss.actors.append(w.alloc, .{ .id = 1, .rule = 0, .maximum = 1, .lowest = 1, .started = 0 });
    var child = host;
    child.id = 2;
    child.wind_step = 2;
    child.gliding = true;
    child.pos.x = 20;
    const before = w.rng.draws;
    try portal.inherit(&w, &child);
    try equal(before + 1, w.rng.draws);
    try equal(25, child.distance);
    try expect(portal.glide(&w, &child));
    try equal(22, child.pos.x);
    try expect(!portal.glide(&w, &child));
    try expect(!child.offTrack());
    try equal(22, child.pos.x);
}

test "replacing a previous round clone preserves partial health and restores the new speed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var blimp = layer;
    blimp.hp = 980;
    var w = try setup(arena.allocator(), &.{blimp}, &.{});
    const b = &w.bloons.items[0];
    b.hp = 479;
    try w.boss.cloned_speed.put(w.alloc, b.id, .{ .layer = b.layer, .speed = 50, .previous_hp = 960 });
    status.refresh(b, &w);
    try equal(50, b.speed.?);
    status.replaceRoundClone(b, &w);
    try equal(488, b.hp);
    try expect(b.speed == null);
    status.replaceRoundClone(b, &w);
    try equal(488, b.hp);
}

test "a boss emission loses damage credit on a blimp split while retaining pops" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var blimp = layer;
    blimp.moab = true;
    blimp.children = &.{ 1, 1 };
    var w = try setup(arena.allocator(), &.{ blimp, layer }, &.{});
    w.bloons.items[0].wave = model.none;
    for ([_]usize{ 0, 0, 1 }, 1..) |index, id| {
        var shot = boss_shot;
        shot.id = @intCast(id);
        try damage.strike(&w, &shot, index);
    }
    try equal(1, w.cycles[0].damage);
    try equal(3, w.cycles[0].pops);
    try equal(0, w.cash);
}

test "spawn damage uses the projectile still registered before weapon travel" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var blimp = layer;
    blimp.hp = 100;
    blimp.moab = true;
    var w = try setup(arena.allocator(), &.{ layer, blimp }, &.{});
    var sabotage = attack;
    sabotage.collidable = false;
    sabotage.damage = 0;
    sabotage.behaviors = &.{.{ .health = .{ .percent = 0.25, .tags = 0, .spawn_only = true } }};
    w.data.attacks = &.{ attack, sabotage };
    w.data.schedule = &.{.{ .frame = 1, .path = 0, .layer = 1, .hp = 100 }};
    try w.addShot(.{ .id = 1, .weapon = 0, .attack = 1, .pos = .{}, .dir = .{}, .ttl = 1, .pierce = 2, .height = 0, .step = 0, .radius = 1, .origin = .{} });
    w.next_shot = 2;
    try rounds.advance(&w);
    try equal(75, w.bloons.items[1].hp);
    try equal(25, w.cycles[0].damage);
}

test "self destruction retains the last health only until the factory flush" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var grave = @import("../boss/state.zig").Actor{ .id = 1, .rule = 0, .maximum = 100, .lowest = 71, .started = 0, .release = w.clock };
    const b = &w.bloons.items[0];
    b.hp = 71;
    try @import("../boss/lych.zig").grave(&w, b, &grave, .{ .initial = 0, .interval = 5, .rush = 2, .destroy = 4 });
    try equal(0, b.hp);
    try equal(1, w.boss.destroyed.items.len);
    try equal(71, w.boss.destroyed.items[0].hp);
    try equal(host.distance, w.boss.destroyed.items[0].distance);
    try rounds.flushBloons(&w, true);
    try equal(0, w.boss.destroyed.items.len);
}

test "a pulse exhausts the parent and leaves its new child for the next collision pass" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var pulse = std.mem.zeroes(@import("../boss/spec.zig").Storm);
    pulse.radius = 8;
    w.data.encounters = &.{.{ .behavior = .{ .Vortex = pulse }, .tier = 1, .elite = false }};
    try w.boss.actors.append(w.alloc, .{ .id = 1, .rule = 0, .maximum = 1, .lowest = 1, .started = 0, .pulse = true });
    var parent = attack;
    parent.triggers = &.{.{ .kind = .exhaust_fraction, .child = 1, .at_bloon = false, .pass_hits = false, .every = 1, .count = 1, .cooldown = 0, .rotation = false, .pierce_fraction = 1, .duration_fraction = -1, .target_position = false }};
    w.data.attacks = &.{ parent, attack };
    try w.addShot(.{ .id = 1, .weapon = 0, .attack = 0, .pos = .{ .x = 5 }, .dir = .{ .x = 1 }, .ttl = 10, .pierce = 1, .height = 0, .step = 1, .radius = 1, .origin = .{} });
    w.next_shot = 2;
    try @import("../boss/storm.zig").projectiles(&w);
    try equal(0, w.shots.items[0].ttl);
    try equal(1, w.created.items.len);
    try equal(5, w.created.items[0].pos.x);
    try equal(1, w.created.items[0].attack);
}

test "a zero-base missile applies its tag bonus only to the struck layer" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var blimp = layer;
    blimp.moab = true;
    blimp.tags = 1;
    blimp.children = &.{1};
    var w = try setup(arena.allocator(), &.{ blimp, layer }, &.{});
    var missile = attack;
    missile.damage = 0;
    missile.modifiers = &.{.{ .tags = 1, .every = false, .invert = false, .multiplier = 1, .add = 450, .uncapped = false }};
    missile.triggers = &.{.{
        .kind = .exhaust_pierce,
        .child = 1,
        .at_bloon = false,
        .pass_hits = false,
        .every = 1,
        .count = 1,
        .cooldown = 2,
        .rotation = false,
        .pierce_fraction = 1,
        .duration_fraction = -1,
        .target_position = false,
    }};
    w.data.attacks = &.{ missile, attack };
    var shot = boss_shot;
    try damage.strike(&w, &shot, 0);
    try equal(1, w.bloons.items[0].layer);
    try equal(1, w.bloons.items[0].hp);
}

test "a hit consuming every child leaves the destroyed target on its original model" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var blimp = layer;
    blimp.moab = true;
    blimp.children = &.{ 1, 1 };
    var w = try setup(arena.allocator(), &.{ blimp, layer }, &.{});
    w.bloons.items[0].altitude = 120;
    const ref = flight.capture(&w.bloons.items[0], &w);
    try damage.degrade(&w, null, 0, 0, 0, 10, &.{});
    try equal(1, w.bloons.items.len);
    try equal(0, w.bloons.items[0].hp);
    try equal(0, flight.surface(ref, &w));
}

test "a copied target keeps its initial height but reads the current model through recycling" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var blimp = layer;
    blimp.moab = true;
    var w = try setup(arena.allocator(), &.{ blimp, layer }, &.{});
    const b = &w.bloons.items[0];
    b.altitude = 124;
    var ref = flight.capture(b, &w);
    try equal(4, flight.surface(ref, &w));
    b.layer = 1;
    b.altitude = 23;
    try equal(3, flight.surface(ref, &w));
    b.hp = 0;
    try equal(104, flight.surface(ref, &w));
    flight.beforeCompact(&ref, &w);
    try equal(@as(?u32, 0), ref.slot);
    ref.recycle(&.{0}, 1);
    b.* = host;
    b.id = 2;
    b.altitude = 128;
    try equal(8, flight.surface(ref, &w));
    // Reuse between cleanup passes, with no further deaths.
    w.cycles[0].pending_target = ref;
    try rounds.flushBloons(&w, true);
    try equal(2, w.cycles[0].pending_target.id);
    try equal(null, w.cycles[0].pending_target.slot);
    ref.recycle(&.{}, 0);
    try equal(null, ref.slot);
}

test "a lingering effect emits at the outgoing bloon height" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var spec = status.grow_block;
    spec.event = .EmitOnDestroyModel;
    spec.payload = 0;
    var w = try setup(arena.allocator(), &.{layer}, &.{spec});
    var b = host;
    b.altitude = 27;
    try status.attachFor(&w, &b, 0, 0, 60);
    b.elapsed += 1;
    try status.popped(&w, &b, true);
    try w.flush();
    try equal(1, w.shots.items.len);
    try equal(27, w.shots.items[0].height);
    try expect(w.shots.items[0].hasHit(b.id));
}

test "a freeze applied after destruction leaves a layer counter on the reused object" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var freeze = status.grow_block;
    freeze.kind = .FreezeModel;
    freeze.name = "CryoIce:Regular:Freeze";
    freeze.layers = 3;
    freeze.frames = 90;
    freeze.speed = 0;
    freeze.cascade = true;
    var w = try setup(arena.allocator(), &.{layer}, &.{freeze});
    try damage.degrade(&w, null, 0, 0, 0, 1, &.{0});
    const pool = &w.targets.charges;
    pool.compact(&w);
    _ = try w.factory.compact(w.alloc, &w.bloons, 0);
    try rounds.flushBloons(&w, false);
    var child = host;
    child.id = 2;
    try pool.spawn(&w, 0, child.id, null);
    try status.attachAfterShot(&w, &child, 0, 0, 0, &attack, true);
    try equal(3, child.effects[0].layers);
    try equal(0, pool.counters.items.len);
}

test "ice immunity removes Arctic Wind on the old host while a new sibling enters" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var freeze = status.grow_block;
    freeze.kind = .FreezeModel;
    freeze.name = "Ice:Regular:Freeze";
    freeze.speed = 0;
    var immune = layer;
    immune.properties = 1;
    var cold = attack;
    cold.immune = 1;
    var w = try setup(arena.allocator(), &.{ layer, immune }, &.{freeze});
    w.data.attacks = &.{cold};
    w.targets.arctic_zones = 1;
    w.data.zones = &.{.{ .pos = .{}, .radius = 100, .group = 1, .exclude = 0, .include = 0, .invisible = false, .scale = 0.4, .grow = false }};
    var b = host;
    try expect(try bloon.move(&b, &w));
    try equal(@as(f32, 0.4), b.zone_scale);
    try status.attachFor(&w, &b, 0, 0, 60);
    b.layer = 1;
    var child = b;
    child.id = 2;
    try status.publish(&w, &b, false);
    try status.publish(&w, &child, true);
    try expect(try bloon.move(&b, &w));
    try expect(try bloon.move(&child, &w));
    try equal(@as(f32, 1), b.zone_scale);
    try equal(@as(f32, 0.4), child.zone_scale);
}

test "a recycled bloon is visible in the previous grid at its original pool slot" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w = try setup(a, &.{layer}, &.{});
    const dead = model.none;
    try w.factory.slots.appendSlice(a, &.{ dead, dead, 0, dead, 1, 2 });
    w.factory.live = 3;
    try w.collisions.beginFill(a, 1);
    w.collisions.addSlot(dead, 1, .{}, 5);
    var copy = try w.collisions.clone(a);
    var factory = try w.factory.clone(a);
    copy.recycle(try factory.begin(a, 59, 3));
    var before = copy.query(.{}, 1, false, false);
    try expect(before.candidate() == null);
    copy.recycle(try factory.begin(a, 60, 3));
    var after = copy.query(.{}, 1, false, false);
    try equal(@as(?usize, 4), after.candidate());
    try expect(after.candidate() == null);
}

test "brew takes the last eligible ally tied at the range boundary" {
    const mixture = @import("../towers/mixture.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    const first = mixture.Ally{ .owner = 2, .pos = .{ .x = 10, .y = 0 }, .height = 0, .shop = 0, .armed = true, .accepts_acid = true };
    var allies = [_]mixture.Ally{ first, first };
    allies[1].pos.x = -10;
    allies[1].owner = 3;
    w.data.allies = &allies;
    const brew = mixture.Recipe{ .acid = false, .permanent = false, .charges = 1, .cap = 1, .exclude = 0 };
    try equal(3, @import("../towers/mixture.zig").select(brew, &w, w.data.weapons[0], 10).?.point.?.ally);
    allies[1].state.block = 1;
    try equal(2, @import("../towers/mixture.zig").select(brew, &w, w.data.weapons[0], 10).?.point.?.ally);
    try expect(@import("../towers/mixture.zig").select(brew, &w, w.data.weapons[0], 9) == null);
}

test "one accepted hit distributes through a child immune to a new hit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var layers = [_]model.Layer{ layer, layer, layer };
    layers[0].children = &.{ 1, 1 };
    layers[1].children = &.{2};
    layers[1].properties = 2;
    layers[1].distribute = false;
    var w = try setup(arena.allocator(), &layers, &.{});
    var payload = attack;
    payload.immune = 2;
    w.data.attacks = &.{payload};
    try damage.degrade(&w, null, 0, 0, 0, 2, &.{});
    try equal(3, w.cycles[0].damage);
    try equal(2, w.bloons.items.len);
    for (w.bloons.items) |b| try equal(2, b.layer);
    w.bloons.items[0].layer = 1;
    try damage.degrade(&w, null, 0, 0, 0, 2, &.{});
    try equal(3, w.cycles[0].damage);
}

test "a regrown split pays for both deeper branches before publishing unpaid siblings" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var layers = [_]model.Layer{ layer, layer, layer };
    layers[0].children = &.{ 1, 1 };
    layers[1].children = &.{2};
    var w = try setup(arena.allocator(), &layers, &.{});
    w.bloons.items[0].restored = 1;
    try damage.degrade(&w, null, 0, 0, 0, 2, &.{});
    try equal(2, w.bloons.items.len);
    try equal(2, w.cash);
    try equal(2, w.cycles[0].damage);
    try expect(!w.bloons.items[0].unpaid and w.bloons.items[1].unpaid);
    try damage.degrade(&w, null, 1, 0, 0, 1, &.{});
    try equal(2, w.cash);
    try damage.degrade(&w, null, 0, 0, 0, 1, &.{});
    try equal(3, w.cash);
}

test "a fortified override restores the unfortified camo parent and keeps the remaining clock" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var layers: [5]model.Layer = @splat(layer);
    layers[0].kind = .Lead;
    layers[0].camo = true;
    layers[0].override_child = .Black;
    layers[1] = layers[0];
    layers[0].fortified = true;
    layers[2].kind = .Black;
    layers[2].camo = true;
    layers[2].grow_to = 3;
    var w = try setup(arena.allocator(), &layers, &.{});
    var b = host;
    var skipped = host;
    try bloon.degrade(&skipped, &w, 2, true);
    try equal(3, skipped.lost[0]);
    try expect(try bloon.move(&b, &w));
    try bloon.degrade(&b, &w, 2, true);
    try equal(1, b.lost[0]);
    b.regrow_in = 7;
    try bloon.degrade(&b, &w, 4, false);
    try equal(7, b.regrow_in);
    try equal(1, b.lost[1]);
    layers[0].override_child = null;
    var ordinary = host;
    try bloon.degrade(&ordinary, &w, 2, false);
    try equal(3, ordinary.lost[0]);
}

test "a processed override survives a later parent without an override" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var layers: [4]model.Layer = @splat(layer);
    layers[0].kind = .White;
    layers[0].override_child = .Pink;
    layers[1].kind = .Zebra;
    layers[2].kind = .Black;
    layers[3].kind = .Pink;
    layers[3].grow_to = 2;
    var w = try setup(arena.allocator(), &layers, &.{});
    var b = host;
    try expect(try bloon.move(&b, &w));
    b.changeLayer(&layers, 1, false);
    try bloon.degrade(&b, &w, 2, false);
    try expect(try bloon.move(&b, &w));
    try bloon.degrade(&b, &w, 3, true);
    try equal(0, b.lost[0]);
}

fn dot(name: []const u8, interval: u32) status.Spec {
    var s = status.grow_block;
    s.name = name;
    s.block_growth = false;
    s.frames = 400;
    s.dot = 0;
    s.unique = true;
    s.interval = interval;
    return s;
}

test "PostDegrade transfers an immediate timer to an already registered delegate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var immediate = dot("medium", 30);
    immediate.immediate = true;
    var w = try setup(arena.allocator(), &.{layer}, &.{ dot("far", 30), immediate });
    const b = &w.bloons.items[0];
    b.hp = 3;
    try status.attach(&w, b, 0, 0, 0);
    const order = b.effects[0].registration.order;
    w.clock += 1;
    w.process_list.lock();
    try status.attach(&w, b, 1, 0, 0);
    try status.publish(&w, b, false);
    try status.runTimed(&w, 0, order);
    try equal(2, b.hp);
    try equal(1, w.process_list.pending.items.len);
    try w.process_list.unlock();
}

test "immediate damage removed during a model update rescales the live root" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var effect = dot("forest", 30);
    effect.immediate = true;
    var parent = layer;
    parent.hp = 10;
    parent.children = &.{ 1, 1 };
    var w = try setup(arena.allocator(), &.{ parent, layer }, &.{effect});
    var hit = attack;
    hit.damage = 10;
    w.data.attacks = &.{hit};
    w.process_list.lock();
    w.bloons.items[0].hp = 10;
    try status.attach(&w, &w.bloons.items[0], 0, 0, 0);
    const outgoing = w.bloons.items[0];
    try status.clear(&w, &w.bloons.items[0], &.{"forest"});
    try status.finishRemoved(&w, 0, &outgoing);
    try w.process_list.unlock();
    try equal(2, w.bloons.items.len);
    try equal(1, w.bloons.items[0].layer);
    try equal(0, w.bloons.items[0].health());
    try equal(1, w.bloons.items[1].health());
}

test "cascading damage on a sibling resets to the lifetime copied at the split" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var effect = dot("burn", 90);
    effect.cascade = true;
    var w = try setup(arena.allocator(), &.{layer}, &.{effect});
    var parent = host;
    try status.attachFor(&w, &parent, 0, 0, 186);
    var child = parent;
    child.id = 2;
    child.elapsed = 30;
    w.clock += 30;
    try status.publish(&w, &child, true);
    child.elapsed += 10;
    w.clock += 10;
    try status.attachFor(&w, &child, 0, 0, 240);
    try equal(196, child.effects[0].expires);
    try equal(190, child.effects[0].due.?);
    try equal(186, parent.effects[0].expires);
}

test "galvanized stun uses the surviving layer and gives siblings a full first tick" {
    const sky = @import("../towers/sky.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var survivor = layer;
    survivor.tags = 4;
    var w = try setup(arena.allocator(), &.{survivor}, &.{});
    var child = host;
    child.id = 2;
    try w.addBloon(child);
    var bolt = attack;
    bolt.behaviors = &.{.{ .sky = &.{.{ .override = .{ .tags = 4, .extra = 1 } }} }};
    w.data.attacks = &.{bolt};
    const rule = sky.Rule{ .charge = .{
        .duration = 180,
        .radius = 30,
        .turn = 0.3,
        .angle = 160,
        .cooldown = 60,
        .stun = 120,
        .damage = 100,
        .bolt = 0,
        .magnet = &.{},
        .types = &.{},
    } };
    try sky.applyStun(&w, &rule, 0, 1, .{}, 0);
    try equal(w.clock + 59, w.bloons.items[0].sky[0].stunned);
    try equal(w.clock + 60, w.bloons.items[1].sky[0].stunned);
}

test "cascading applications reset the first duration and keep its damage model and cadence" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var effect = dot("burn", 90);
    effect.cascade = true;
    var w = try setup(arena.allocator(), &.{layer}, &.{ effect, effect });
    var b = host;
    try status.attachFor(&w, &b, 0, 0, 186);
    b.elapsed = 30;
    w.clock += 30;
    try status.attachFor(&w, &b, 1, 0, 240);
    try equal(1, b.effects.len);
    try equal(0, b.effects[0].spec);
    try equal(216, b.effects[0].expires);
    try equal(190, b.effects[0].due.?);
    try equal(1, w.process_list.effect_order);
}

test "a copied cascading shock refreshes only its remaining duration and keeps the tick cadence" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var effect = dot("shock", 57);
    effect.cascade = true;
    effect.layers = 5;
    var w = try setup(arena.allocator(), &.{layer}, &.{effect});
    var b = host;
    try status.attachFor(&w, &b, 0, 0, 60);
    b.elapsed = 30;
    w.clock += 30;
    try status.degrade(&w, &b, false, true);
    try status.publish(&w, &b, true);
    b.elapsed += 10;
    w.clock += 10;
    try status.attachFor(&w, &b, 0, 0, 60);
    try equal(70, b.effects[0].expires);
    try equal(157, b.effects[0].due.?);
    try equal(5, b.effects[0].layers);
}

test "a later application keeps the original damage callback after the first timer expires" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var effect = dot("acid", 120);
    effect.frames = 40;
    var w = try setup(arena.allocator(), &.{layer}, &.{effect});
    const b = &w.bloons.items[0];
    try status.growthZone(&w, b, true);
    try status.attach(&w, b, 0, 0, 0);
    b.elapsed = 10;
    w.clock += 10;
    try status.attach(&w, b, 0, 0, 0);
    try equal(3, b.effects.len);
    try equal(40, b.effects[0].expires);
    try equal(220, b.effects[0].due.?);
    try expect(b.effects[1].due == null);
    w.clock += 30;
    try status.update(&w, 0, 40, .dot_expiry);
    try equal(2, b.effects.len);
    try equal(50, b.effects[0].expires);
    try equal(220, b.effects[0].due.?);
    try equal(1, b.effects[0].registration.order);
    try equal(1, w.process_list.effect_order);
}

test "unique damage effects keep both timed slots but install one child callback" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const effects = [_]status.Spec{ dot("fast", 30), dot("slow", 120) };
    var w = try setup(arena.allocator(), &.{layer}, &effects);
    var b = host;
    try status.growthZone(&w, &b, true);
    try status.attach(&w, &b, 0, 0, 0);
    try status.attach(&w, &b, 0, 0, 0);
    try equal(1, w.process_list.effect_order);
    w.clock += 10;
    try status.attach(&w, &b, 1, 0, 0);
    try equal(4, b.effects.len);
    var child = b;
    w.clock += 3;
    try status.publish(&w, &child, true);
    try equal(4, w.process_list.effect_order);
    try equal(1, child.effects[0].spec);
    try equal(3, child.effects[0].registration.order);
    try equal(4, child.effects[2].registration.order);
    try expect(child.effects[3].due == null);
    for (child.effects) |e| {
        if (e.registration.order == 3) try equal(110 + effects[e.spec].interval, e.due.?);
        if (e.registration.order == 4) try equal(113 + effects[e.spec].interval, e.due.?);
    }
    try expect(!child.zone_blocks_growth and child.growth_blocked);
    try bloon.enterZones(&child, &w);
    try equal(5, child.effects.len);
    try expect(child.zone_blocks_growth);
    try status.growthZone(&w, &child, false);
    try expect(child.growth_blocked and b.growth_blocked);
    try equal(4, child.effects.len);
    try equal(4, b.effects.len);
}

test "only changes in vine models re-register forest zones" {
    const forest = @import("../towers/forest.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const effect = dot("forest", 30);
    var other = effect;
    other.dot = 1;
    var w = try setup(arena.allocator(), &.{layer}, &.{ effect, other });
    var altered = attack;
    altered.immune = 17;
    const old = forest.Config{ .limit = 360, .growth = 0.05, .step = 6, .offset = 1, .areas = &.{.{ .radius = 100, .on_screen = true, .effect = 0 }} };
    var new = old;
    new.areas = &.{.{ .radius = 100, .on_screen = true, .effect = 1 }};
    w.data.attacks = &.{ attack, attack };
    try expect(!forest.changed(old, new, &w.data));
    w.data.attacks = &.{ attack, altered };
    try expect(forest.changed(old, new, &w.data));
}

test "inactive track attacks shuffle visible segments once on their first process pass" {
    const supply = @import("../towers/supply.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var global = attack;
    global.reach = 2000;
    global.through = true;
    w.data.attacks = &.{global};
    w.data.paths = &.{.{ .length = 28, .spawn = 0, .leak = 28, .segments = &.{.{ 136, 0, 1, 0, 28 }} }};
    const spec = powers.Attack{
        .duration = 60,
        .once = false,
        .processNow = false,
        .require = false,
        .replace = false,
        .roundEnd = true,
        .group = &.{.{ .attack = 0, .mode = .Track, .auto = false, .mainRotation = false, .spin = 0, .starting = 0 }},
    };
    const draws = w.rng.draws;
    var cache = try supply.AbilityTrack.create(arena.allocator(), &w, &spec, 0, .{}, 0);
    try equal(2, cache.order.len);
    try equal(draws, w.rng.draws);
    cache.process(&w);
    cache.process(&w);
    try equal(draws + 2, w.rng.draws);
}

test "newly generated vine bands activate on the following zone pass" {
    const forest = @import("../towers/forest.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const config = forest.Setup{
        .slot = 0,
        .limit = 24,
        .growth = 0.05,
        .step = 6,
        .rings = &.{&.{}},
        .areas = &.{.{ .radius = 24, .on_screen = true, .effect = 0 }},
        .initial = .{ .radius = 12, .generated = 6, .ring = 0 },
    };
    var state = config.initial;
    var w = try setup(arena.allocator(), &.{layer}, &.{dot("forest", 30)});
    w.bloons.items[0].pos.x = 11;
    try @import("../towers/forest.zig").update(&state, &w, &config);
    try equal(12, state.generated);
    try equal(0, w.bloons.items[0].effects.len);
    w.clock += 1;
    try @import("../towers/forest.zig").update(&state, &w, &config);
    try equal(1, w.bloons.items[0].effects.len);
}

test "orbit updates existing display projectiles independently of damage reload" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    const orbit = @import("../towers/orbit.zig");
    var state = orbit.State{};
    const spec = orbit.Config{ .count = 3, .radius = 24, .pierce = 11 };
    w.bloons.items[0].pos.x = 100;
    try state.process(&w, 0, spec);
    try w.flush();
    try equal(3, w.shots.items.len);
    try equal(3, state.angle);
    w.bloons.items[0].pos.x = 10;
    try state.process(&w, 0, spec);
    try w.flush();
    try equal(6.5, state.angle);
    try equal(3, w.shots.items.len);
    try equal(4, w.next_shot);
    for (w.shots.items) |shot| {
        try equal(11, shot.pierce);
        try expect(@abs(shot.pos.len2() - 576) < 0.001);
    }
}

test "a grown vine covers offscreen track and checks due damage on zone exit" {
    const forest = @import("../towers/forest.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const config = forest.Setup{
        .slot = 0,
        .limit = 180,
        .growth = 0,
        .step = 6,
        .rings = &.{},
        .areas = &.{.{ .radius = 180, .on_screen = true, .effect = 0 }},
        .initial = .{ .radius = 180, .generated = 180, .ring = 0 },
    };
    for ([_]u32{ 29, 30 }) |elapsed| {
        var state = config.initial;
        var w = try setup(arena.allocator(), &.{layer}, &.{dot("forest", 30)});
        w.bloons.items[0].hp = 5;
        w.bloons.items[0].pos.x = 180;
        try @import("../towers/forest.zig").update(&state, &w, &config);
        try equal(1, w.bloons.items[0].effects.len);
        w.clock += elapsed;
        w.bloons.items[0].pos.x = 181;
        try @import("../towers/forest.zig").update(&state, &w, &config);
        try equal(0, w.bloons.items[0].effects.len);
        try equal(@as(u32, if (elapsed == 30) 4 else 5), w.bloons.items[0].hp);
    }
}

test "a removed tick samples the outgoing tags and damages only the original survivor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var layers = [_]model.Layer{ layer, layer };
    layers[0].moab = true;
    layers[0].children = &.{ 1, 1 };
    layers[1].hp = 10;
    layers[1].tags = 1;
    var payload = attack;
    payload.modifiers = &.{.{ .tags = 1, .every = false, .invert = false, .multiplier = 1, .add = 2, .uncapped = false }};
    const effects = [_]status.Spec{dot("periodic", 30)};
    for ([_]u32{ 29, 30 }) |elapsed| {
        var w = try setup(arena.allocator(), &layers, &effects);
        w.data.attacks = &.{payload};
        try status.attach(&w, &w.bloons.items[0], 0, 0, 0);
        w.clock += elapsed;
        try damage.degrade(&w, null, 0, 0, 0, 1, &.{});
        try equal(2, w.bloons.items.len);
        try equal(@as(u32, if (elapsed == 30) 9 else 10), w.bloons.items[0].hp);
        try equal(10, w.bloons.items[1].hp);
        for (w.bloons.items) |b| try equal(0, b.effects.len);
    }
}

test "acidic mixture reaches nested periodic damage and survives a bank clone" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var base = [_]model.Attack{ attack, attack };
    base[0].damage = 0;
    base[0].effects = &.{ 0, 1 };
    base[1].immune = 9;
    var periodic = dot("damage", 30);
    periodic.dot = 1;
    const modifier = model.Modifier{ .tags = 1, .every = false, .invert = false, .multiplier = 1, .add = 1, .uncapped = false };
    var lingering = status.grow_block;
    lingering.event = .EmitOnDestroyModel;
    lingering.payload = 1;
    var bank = variants.Bank{ .base_specs = &.{ periodic, lingering } };
    const id = try bank.derive(arena.allocator(), &base, 0, .{}, &.{
        .{ .kind = .acidicMixture, .value = 0, .modifier = &modifier },
        .{ .kind = .damage, .value = 4 },
    });
    const copy = try bank.clone(arena.allocator());
    const status_id = copy.get(&base, id).effects[0];
    const amended = copy.get(&base, copy.statuses()[status_id].dot);
    try equal(8, amended.immune);
    var tagged = layer;
    tagged.tags = 1;
    try equal(2, eval.directDamage(amended, &tagged, 0));
    try equal(1, eval.directDamage(amended, &layer, 0));
    const emitted = copy.statuses()[copy.get(&base, id).effects[1]];
    try equal(5, eval.directDamage(copy.get(&base, emitted.payload), &layer, 0));
    try equal(6, eval.directDamage(copy.get(&base, emitted.payload), &tagged, 0));
    try equal(9, base[1].immune);
    try equal(1, copy.statuses()[0].dot);
}

test "a vulnerable bloon can still occupy a protected path segment" {
    const track = @import("../core/track.zig");
    const protected = track.Effect{ .immune = true, .moab_immune = true, .speed = 1 };
    const path = track.Path{
        .length = 21,
        .spawn = 0,
        .leak = 21,
        .bends = &.{ 0, 5, 12, 21 },
        .effects = &.{ protected, protected, .{ .immune = true, .moab_immune = false, .speed = 1 }, .{ .immune = false, .moab_immune = false, .speed = 1 } },
    };
    try expect(!path.effect(6).moab_immune);
    try expect(!path.canTargetSegment(6, null));
    try expect(path.canTargetSegment(7, null));
    try expect(path.canTargetSegment(7, true));
    try expect(!path.canTargetSegment(7, false));
}

test "a visible segment can supply sight for an obstructed circle inside the search envelope" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var blimp = layer;
    blimp.moab = true;
    blimp.circles = &.{.{ -5, 0, 5 }};
    var w = try setup(arena.allocator(), &.{blimp}, &.{});
    const track = @import("../core/track.zig");
    var points = [_]track.Vec{.{ .x = 18, .y = 5 }};
    w.caches = &.{.{ .points = &points, .count = 1, .heights = null, .height_count = 0 }};
    w.cached = true;
    w.bloons.items[0].pos = .{ .x = 18 };
    w.collisionAxis(0).* = .{ .y = 1 };
    w.data.terrain = .{ .walls = &.{.{ .height = 5, .edges = &.{.{ 5, -1, 5, 1 }} }} };
    const select = bloon.select;
    const weapon = w.data.weapons[0];
    const aim = select(&w, weapon, &attack, null, null) orelse return error.MissedCircle;
    try equal(-5, aim.offset.x);
    points[0] = .{ .x = 50 };
    w.data.terrain = .{};
    try expect(select(&w, weapon, &attack, null, null) == null);
}

test "a segment visible from the owner can be obstructed from the rotated eject point" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    const track = @import("../core/track.zig");
    const points = [_]track.Vec{.{ .x = 9 }};
    w.caches = &.{.{ .points = &points, .count = 1, .heights = null, .height_count = 0 }};
    w.cached = true;
    w.data.terrain = .{ .walls = &.{.{ .height = 5, .edges = &.{.{ 5, -3, 5, -0.5 }} }} };
    const select = bloon.select;
    const weapon = w.data.weapons[0];
    var a = attack;
    a.eject = .{ 2, 1, 0 };
    try expect(select(&w, weapon, &a, null, null) != null);
    a.check_eject = true;
    try expect(select(&w, weapon, &a, null, null) == null);
    a.through = true;
    try expect(select(&w, weapon, &a, null, null) != null);
}

test "a timed projectile uses round time and samples the live host at its process slot" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var timer = status.grow_block;
    timer.event = .ProjectileOverTimeModel;
    timer.interval = 2;
    timer.payload = 0;
    timer.self_hit = false;
    var w = try setup(arena.allocator(), &.{layer}, &.{timer});
    const b = &w.bloons.items[0];
    try status.attachFor(&w, b, 0, 0, 10);
    w.clock += 1;
    b.elapsed += 1;
    try status.attachFor(&w, b, 0, 0, 10);
    try equal(102, b.effects[0].due.?);
    try equal(1, w.process_list.effect_order);
    w.clock += 1;
    try status.update(&w, 0, 2, .combat);
    try status.update(&w, 0, 2, .dot_expiry);
    try equal(0, w.created.items.len);
    b.pos.x = 42;
    b.altitude = 27;
    try status.runTimed(&w, 0, w.process_list.active.items[1].timed_effect.order);
    try equal(104, b.effects[0].due.?);
    try w.flush();
    try equal(1, w.shots.items.len);
    const shot = w.shots.items[0];
    try equal(42, shot.origin.x);
    try equal(27, shot.height);
    try std.testing.expectEqualSlices(u32, &.{b.id}, shot.hits.items);
}

test "a timed emission on expiry fires once even if the process deadline coincides" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var timer = status.grow_block;
    timer.event = .ProjectileOverTimeModel;
    timer.interval = 2;
    timer.payload = 0;
    timer.emit_on_destroy = true;
    var w = try setup(arena.allocator(), &.{layer}, &.{timer});
    try status.attachFor(&w, &w.bloons.items[0], 0, 0, 2);
    w.clock += 2;
    w.bloons.items[0].pos.x = 12;
    try status.update(&w, 0, 2, .before_move);
    w.bloons.items[0].pos.x = 13;
    try status.update(&w, 0, 2, .dot_expiry);
    try status.runTimed(&w, 0, w.process_list.active.items[1].timed_effect.order);
    try equal(0, w.bloons.items[0].effects.len);
    try equal(1, w.created.items.len);
    try equal(12, w.created.items[0].pos.x);
}

test "a queued damage callback rechecks the current deadline before dealing damage" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const effects = [_]status.Spec{dot("slow", 30)};
    var w = try setup(arena.allocator(), &.{layer}, &effects);
    const b = &w.bloons.items[0];
    b.hp = 3;
    try status.attach(&w, b, 0, 0, 0);
    w.clock = 130;
    try status.update(&w, 0, 30, .dot_expiry);
    try equal(130, b.effects[0].due.?);
    var delayed = b.effects[0];
    delayed.due = 131;
    b.effects = &.{delayed};
    try status.runTimed(&w, 0, w.process_list.active.items[1].timed_effect.order);
    try equal(3, b.hp);
    w.clock = 131;
    try status.update(&w, 0, 31, .dot_expiry);
    try status.runTimed(&w, 0, w.process_list.active.items[1].timed_effect.order);
    try equal(2, b.hp);
    try equal(161, b.effects[0].due.?);
}

const graph = @import("../catalog/catalog.zig");
const sim = @import("match.zig");
const support = @import("../towers/support.zig");
const grants = @import("../towers/grants.zig");
const powers = @import("../powers/powers.zig");

const test_profile = graph.Profile{
    .name = "DartMonkey",
    .shop = 0,
    .upgrades = &.{},
    .targets = &.{.First},
    .weapons = &.{},
    .range = 10,
    .camo = false,
    .provider = 0,
    .supplies = false,
    .through = false,
    .height = 0,
};

fn towerCatalog(a: std.mem.Allocator, profiles: []const graph.Profile) !graph.Catalog {
    const w = try setup(a, &.{layer}, &.{});
    return .{ .arena = .init(a), .caches = w.caches, .data = .{
        .schema = 1,
        .snapshot_hash = "",
        .models_hash = "",
        .map = "",
        .mode = "",
        .player = 0,
        .start = 1,
        .end = 1,
        .sell = 0,
        .recharge = 1,
        .max_shield = 0,
        .no_sell = false,
        .progressive = false,
        .setup = w.data,
        .lanes = &.{},
        .split = .{ .lanes = &.{} },
        .info = &.{},
        .children_first = &.{},
        .super_tag = 0,
        .rounds = &.{},
        .profiles = profiles,
        .surfaces = &.{},
        .shop = &.{.{ .name = "DartMonkey", .base = 0, .price = 0, .paid = 0, .available = true, .remaining = null, .free = 0, .shape = .{ .radius = 1 }, .sites = &.{} }},
    } };
}

fn addTower(m: *sim.Match, profile: u32) !void {
    const id: i64 = @intCast(m.towers.items.len + 1);
    try m.towers.append(m.storage.allocator(), .{ .id = id, .shop = 0, .profile = profile, .pos = .{}, .terrain = .{}, .worth = 1, .range = 10 });
    try m.abilities.bind(m, m.tower(id).?, &.{});
}

test "Apopalypse advances the emission clock past the victory round and pays by spawn round" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var profile = test_profile;
    profile.weapons = &.{.{ .attack = 0 }};
    var catalog = try towerCatalog(arena.allocator(), &.{profile});
    const d = &catalog.data;
    d.mode = "Apopalypse";
    d.start = 60;
    d.end = 60;
    d.setup.bloons = &.{};
    d.setup.weapons = &.{};
    d.setup.firing = 0;
    var gun = attack;
    gun.collidable = false;
    d.setup.attacks = &.{gun};
    d.split.lanes = &.{0};
    d.rounds = &.{
        .{ .groups = &.{.{ .layer = 0, .count = 2, .start = 0, .end = 2 }}, .income = 0.5, .reward = 160 },
        .{ .groups = &.{.{ .layer = 0, .count = 2, .start = 0, .end = 200 }}, .income = 0.2, .reward = 161 },
    };
    const m = try sim.Match.create(&catalog, null);
    defer m.destroy();
    try addTower(m, 0);
    try m.start();
    try m.advance(2, true);
    try equal(2, m.frame);
    try equal(60, m.number);
    try equal(61, m.spawning());
    try equal(2, m.world.?.bloons.items.len);
    try equal(1, m.world.?.fires.items.len);
    try m.advance(1, true);
    const w = &m.world.?;
    try equal(3, m.frame);
    try equal(3, w.bloons.items.len);
    try equal(60, w.bloons.items[0].wave);
    try equal(61, w.bloons.items[2].wave);
    try damage.degrade(w, null, 0, 0, 0, 1, &.{});
    try damage.degrade(w, null, 1, 0, 0, 2, &.{});
    try equal(1, w.cash);
    try m.advance(1, true);
    try equal(sim.Phase.victory, m.phase);
    try equal(60, m.number);
    try equal(161, m.cash);
    try equal(1, m.world.?.bloons.items.len);
    try equal(61, m.world.?.bloons.items[0].wave);
}

test "Apopalypse resets missed shots before weapons fire on the last emission tick" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var flow = @import("overlap.zig").State{ .last = 2 };
    try flow.push(w.alloc, 1);
    w.overlap = &flow;
    w.data.schedule = &.{.{ .frame = 1, .path = 0, .layer = 0, .hp = 1 }};
    var gun = attack;
    gun.reach = 100;
    gun.missed_rate = 0.25;
    w.data.attacks = &.{gun};
    w.cycles[0].fraction = 0.875;
    w.cycles[0].timing.pierce_fraction = 0.5;
    try rounds.advance(&w);
    try expect(flow.next);
    try equal(1, w.fires.items.len);
    try equal(1, w.shots.items.len);
    try equal(0.25, w.cycles[0].fraction);
    try equal(0.5, w.cycles[0].timing.pierce_fraction);
}

test "Temple skips a same-clock sacrifice and records the next distinct one" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var profile = test_profile;
    profile.support.category = 1;
    var catalog = try towerCatalog(arena.allocator(), &.{profile});
    const m = try sim.Match.create(&catalog, null);
    defer m.destroy();
    try addTower(m, 0);
    try addTower(m, 0);
    const tower = m.tower(1).?;
    const spec = @import("../towers/temple.zig").Spec{ .name = "Temple", .delay = 30, .count = 3, .rules = &.{} };
    var ids: [2]i64 = undefined;
    try equal(0, try tower.temple.upgrade(m, tower, &spec, &ids));
    try equal(0, tower.temple.count);
    try equal(30, tower.temple.until);
    m.clock = 1;
    try equal(1, try tower.temple.upgrade(m, tower, &spec, &ids));
    try equal(2, ids[0]);
    try equal(1, tower.temple.count);
    try equal(31, tower.temple.until);
    try equal(0, try tower.temple.upgrade(m, tower, &spec, &ids));
    try equal(1, tower.temple.count);
}

test "CTA excludes its caster, fake activates peers and yields to Homeland per recipient" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cta = powers.Effect{ .arms = .{ .duration = 10, .name = "CallToArms", .local = true, .factor = 1.5 } };
    const homeland = powers.Effect{ .arms = .{ .duration = 20, .name = "HomelandDefense", .local = false, .factor = 2 } };
    const spec = powers.Spec{
        .key = "cta",
        .name = "CTA",
        .cooldown = 60,
        .between = true,
        .cost = 0,
        .enabled = true,
        .addedViaUpgrade = null,
        .passive = &.{},
        .shared = false,
        .roundLimit = 0,
        .gameLimit = 0,
        .extra = 0,
        .startReady = true,
        .scale = 0,
        .reset = false,
        .restricted = false,
        .hidden = false,
        .sharedWith = &.{},
        .overfill = null,
        .effects = &.{cta},
        .missing = &.{},
    };
    var upgraded = spec;
    upgraded.effects = &.{homeland};
    var profiles: [2]graph.Profile = @splat(test_profile);
    profiles[0].abilities = &.{spec};
    profiles[1].abilities = &.{upgraded};
    var catalog = try towerCatalog(arena.allocator(), &profiles);
    const m = try sim.Match.create(&catalog, null);
    defer m.destroy();
    try addTower(m, 0);
    try addTower(m, 0);
    try addTower(m, 1);
    const slots = m.abilities.slots.items;
    try grants.apply(m, m.tower(1).?, null, &cta);
    try expect(grants.find(m, 1, .arms) == null);
    try equal(10, slots[1].timer.until);
    try expect(!slots[1].usable(m) and slots[2].usable(m));
    try grants.apply(m, m.tower(3).?, null, &homeland);
    try equal(20, slots[1].timer.until);
    try equal(3, m.abilities.grants.items.len);
    try equal(1.5, grants.find(m, 3, .arms).?.effect.arms.factor);
    try grants.put(m, 2, &cta, 10);
    try equal(2, grants.find(m, 2, .arms).?.effect.arms.factor);
    m.abilities.grants.clearRetainingCapacity();
    try expect(!slots[0].usable(m));
    m.clock = 20;
    try expect(slots[0].usable(m));
}

test "rate support limits each mutator ID in priority order and stacks nonunique providers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buffs: [4]support.Buff = @splat(.{ .group = 0, .kind = .rate, .value = 0.5, .own = false, .everywhere = true });
    buffs[1].priority = 2;
    buffs[1].value = 0.9;
    buffs[2].priority = 2;
    buffs[2].value = 0.8;
    buffs[3].group = 1;
    buffs[3].unique = false;
    var providers = test_profile;
    providers.support.buffs = &buffs;
    var catalog = try towerCatalog(arena.allocator(), &.{ test_profile, providers });
    const m = try sim.Match.create(&catalog, null);
    defer m.destroy();
    try addTower(m, 0);
    try addTower(m, 1);
    try addTower(m, 1);
    m.refresh();
    const result = try support.effectsFor(m, m.tower(1).?);
    try equal(3, result.count);
    // The equal priority pair is inserted at the first equal midpoint.
    try equal(@as(f32, 0.8), result.items[0].value);
    try equal(0.5, result.items[1].value);
    try equal(0.5, result.items[2].value);
}

const boss_shot = projectile.Shot{ .id = 1, .weapon = 0, .attack = 0, .pos = .{}, .dir = .{ .x = 1 }, .ttl = 30, .pierce = 1, .height = 0, .step = 1, .radius = 1, .origin = .{} };

test "boss entry destroys tagged live and queued shots without expiring ordinary shots" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var boss_layer = layer;
    boss_layer.encounter = 0;
    var w = try setup(arena.allocator(), &.{boss_layer}, &.{});
    var spikes = attack;
    spikes.setBehaviors(&.{.{ .expire_on_boss_spawn = true }});
    w.data.attacks = &.{ spikes, attack };
    w.data.encounters = &.{.{ .tier = 1, .elite = false, .behavior = .Bloonarius }};
    var shot = boss_shot;
    for (1..5) |i| {
        shot.id = @intCast(i);
        shot.attack = @intCast((i - 1) % 2);
        if (i <= 2) try w.addShot(shot) else try w.queueShot(shot);
    }
    try @import("../boss/runtime.zig").enter(&w, &w.bloons.items[0]);
    try equal(1, w.shots.items.len);
    try equal(1, w.created.items.len);
    try w.flush();
    try w.process_list.flush(&w);
    try equal(2, w.shots.items[0].id);
    try equal(4, w.shots.items[1].id);
}

test "Vortex shield skips noncollidable, CantBeReflected and power shots at both radii before RNG" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var attacks: [4]model.Attack = @splat(attack);
    attacks[0].collidable = false;
    attacks[1].setBehaviors(&.{.{ .cant_be_reflected = true }});
    attacks[2].setBehaviors(&.{.{ .power_projectile = true }});
    w.data.attacks = &attacks;
    w.data.encounters = &.{.{ .tier = 1, .elite = false, .behavior = .{ .Vortex = .{
        .stun_radius = 0,
        .stun = 0,
        .paragon_scale = 1,
        .lock_sale = false,
        .knockback = 0,
        .movement = 1,
        .shield = 10,
        .pulse = 10,
        .radius = 10,
        .ignore_powers = true,
        .reflect = 10,
        .inner = 2,
        .outer = 10,
        .damping = 1,
        .speed = 1,
        .debuff = 0,
    } } }};
    try w.boss.actors.append(w.alloc, .{ .id = host.id, .rule = 0, .maximum = 1, .lowest = 1, .started = w.clock, .reflect = w.clock });
    var shot = boss_shot;
    for (0..4) |i| {
        shot.attack = @intCast(i);
        for ([_]f32{ 0, -5 }) |x| {
            shot.pos.x = x;
            try w.addShot(shot);
            shot.id += 1;
        }
    }
    var rng = w.rng;
    _ = rng.double();
    @import("../boss/storm.zig").afterMove(&w, &w.bloons.items[0], &w.boss.actors.items[0], w.data.encounters[0].behavior.Vortex);
    for (w.shots.items[0..6]) |s| {
        try equal(1, s.dir.x);
        try equal(30, s.ttl);
    }
    // FinishTravel compacts this shot after the process iterator closes.
    try equal(0, w.shots.items[6].ttl);
    try expect(!w.shots.items[6].travel_due);
    try expect(w.shots.items[7].dir.x < 0);
    try equal(rng.double(), w.rng.double());
}

test "IgnoreAllMutators permits named exceptions and restricts hostile mutations to specific base IDs" {
    const Mutation = support.Mutation;
    try expect(!Mutation.classify("Village:Rate").permits("AmbushBot"));
    for ([_][]const u8{ "DisplayModel_FreezeWater", "BottleHotSauce" }) |id| try expect(Mutation.classify(id).permits("PortableLakePro"));
    for ([_][]const u8{ "TowerStun", "TowerFreeze", "MagmaDebuff" }) |id| {
        try expect(!Mutation.classify(id).permits("PortableLakePro"));
        try expect(Mutation.classify(id).permits("AmbushBot"));
        try expect(Mutation.classify(id).permits("SentryParagonGreen"));
        try expect(Mutation.classify(id).permits("BuccaneerParagonPlane"));
    }
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var target = test_profile;
    target.ignore_mutators = true;
    var catalog = try towerCatalog(arena.allocator(), &.{target});
    const m = try sim.Match.create(&catalog, null);
    defer m.destroy();
    try addTower(m, 0);
    var zone = powers.Effect{ .zone = .{ .duration = 10, .name = "BottleHotSauce", .base = 1, .tiers = &.{}, .buff = .{ .kind = .damage, .value = 3 } } };
    try grants.put(m, 1, &zone, 10);
    try equal(1, (try support.effectsFor(m, m.tower(1).?)).count);
    zone.zone.name = "TowerFreeze";
    try equal(0, (try support.effectsFor(m, m.tower(1).?)).count);
}

test "round setup restores the gear immediately and live spins follow the weapon turn" {
    const events = @import("../maps/map_events.zig");
    const track = @import("../core/track.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var catalog = try towerCatalog(arena.allocator(), &.{test_profile});
    catalog.data.start = 3;
    catalog.data.end = 4;
    const area = track.Area{ .outer = .{
        .edges = &.{ .{ -5, -5, 5, -5 }, .{ 5, -5, 5, 5 }, .{ 5, 5, -5, 5 }, .{ -5, 5, -5, -5 } },
        .bounds = .{ -5, -5, 5, 5 },
    }, .holes = &.{}, .height = 0 };
    catalog.data.surfaces = &.{.{ .types = 1, .allowed = 1 }};
    catalog.data.maps = .{
        .regions = &.{.{ .area = area, .enabled = true, .wall = null, .circles = &.{} }},
        .order = &.{0},
        .motions = &.{.{ .regions = &.{0}, .rotation = 90, .duration = 1.0 / 60.0 }},
        .events = &.{.{ .id = 1, .active = true, .once = false, .all = false, .triggers = &.{.{ .kind = .after, .round = 1, .period = 1 }}, .steps = &.{.{ .kind = .motion, .target = 0 }} }},
    };
    const m = try sim.Match.create(&catalog, null);
    defer m.destroy();
    try expect(!m.maps.motion.moving);
    // Round 3 starts with CurrentRound 2 and one completed rotation.
    const first = m.maps.areas[0].outer.edges[0];
    try expect(first[0] > 0 and first[1] < 0);
    try addTower(m, 0);
    m.tower(1).?.pos.x = 2;
    events.notify(m, .{ .kind = .after, .number = m.number });
    events.before(m);
    try equal(2, m.tower(1).?.pos.x);
    m.tick += 1;
    m.maps.motion.advance(m, .rotations);
    try equal(2, m.tower(1).?.pos.y);
    try expect(!m.maps.motion.moving);
}

test "Long Arm doubles supported range before ascension adds projectile pierce" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var hero = test_profile;
    hero.ascension = .{ .pierce = 30, .damage = 24, .orb_pierce = 5, .orb_damage = 180, .delay = 300 };
    var provider = test_profile;
    provider.support.buffs = &.{.{ .group = 0, .kind = .range, .value = 0.2, .own = false, .everywhere = true }};
    var catalog = try towerCatalog(arena.allocator(), &.{ hero, provider });
    const m = try sim.Match.create(&catalog, null);
    defer m.destroy();
    try addTower(m, 0);
    try addTower(m, 1);
    const t = m.tower(1).?;
    t.ascended = 0;
    const light = powers.Effect{ .light = .{ .duration = 10, .scale = 2, .radius = 1, .immune = 0, .damage = 1 } };
    try grants.put(m, t.id, &light, 10);
    m.refresh();
    try equal(24, t.range);
    const effects = try support.effectsFor(m, t);
    var scaled = false;
    for (effects.slice()) |effect| {
        if (effect.kind == .light) scaled = true;
        if (effect.kind == .pierce) {
            try expect(scaled);
            try equal(30, effect.value);
            return;
        }
    }
    return error.MissingAscension;
}

test "falcon checks one degradation path when predicting a lethal grab" {
    var layers = [_]model.Layer{ layer, layer, layer };
    layers[0].children = &.{ 1, 1 };
    layers[1].children = &.{ 2, 2 };
    layers[1].hp = 3;
    var victim = host;
    victim.hp = 2;
    try equal(6, try bloon.totalHealth(&layers, &victim));
}

test "dark Adora transition runs a paid regen sale and leaves the obstacle reusable" {
    const events = @import("../maps/map_events.zig");
    const maps = @import("../maps/maps.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var catalog = try towerCatalog(arena.allocator(), &.{test_profile});
    catalog.data.surfaces = &.{.{ .types = 0, .allowed = 0 }};
    catalog.data.maps = .{
        .regions = &.{.{ .area = maps.inactive, .enabled = true, .wall = null, .circles = &.{} }},
        .order = &.{0},
        .obstacles = &.{.{ .id = 5, .name = "RegenRemovableModel_Test", .position = .{ 0, 0 }, .active = true, .price = 10, .increases = false, .increment = 0, .destroy = true, .stacked = false, .regions = &.{0}, .regen = .{ .deactivate = true, .first = 1, .step = 1, .amount = 5 } }},
        .events = &.{
            .{ .id = 1, .active = true, .once = false, .all = false, .triggers = &.{.{ .kind = .tower, .tower = "Adora", .tcboo = true }}, .steps = &.{.{ .kind = .sell, .target = 0 }} },
            .{ .id = 2, .active = true, .once = false, .all = false, .triggers = &.{.{ .kind = .sold, .object = 5 }}, .steps = &.{} },
        },
    };
    const m = try sim.Match.create(&catalog, null);
    defer m.destroy();
    try addTower(m, 0);
    try addTower(m, 0);
    const signal = events.Signal{ .kind = .tower, .id = 1 };
    m.cash = 14;
    try expect(!maps.sellRegen(m, 0));
    m.cash = 30;
    m.tower(1).?.temple.vengeful = true;
    events.notify(m, signal);
    m.tower(2).?.ascended = 0;
    m.tower(2).?.pos.x = 11;
    events.notify(m, signal);
    try equal(0, m.maps.events[0].count);
    m.tower(2).?.pos.x = 10;
    events.notify(m, signal);
    events.notify(m, signal);
    try equal(1, m.maps.events[0].count);
    try equal(1, m.maps.events[1].count);
    try equal(15, m.cash);
    try expect(!m.maps.sales[0].sold and !m.maps.sales[0].active and m.maps.modes[0] == .hidden);
}

test "child audit traverses nested attacks and reports unknown behavior names" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try @import("../ingest/json.zig").Node.parse(a,
        \\{"units":[{"attack":{"remainingBehaviors":["CircleFootprintModel"],"nested":{"attack":{"remainingBehaviors":["UnmodeledChild"]}}}}]}
    );
    var audit = @import("../ingest/units.zig").ChildAudit{};
    try audit.inspect(a, root);
    try equal(2, audit.inspected);
    try equal(1, audit.gaps.count());
    try equal(1, audit.gaps.get("UnmodeledChild").?);
}

test "activated attacks follow their owner's weapons before the next tower" {
    const Order = @import("process.zig").Order;
    const Slot = struct { owner: i64 };
    const slots = [_]Slot{ .{ .owner = 1 }, .{ .owner = 1 }, .{ .owner = 2 }, .{ .owner = 1 }, .{ .owner = 1 }, .{ .owner = 2 } };
    var order = try Order.init(std.testing.allocator, 3, slots.len);
    defer std.testing.allocator.free(order.slots);
    try order.includeActivated(std.testing.allocator, &slots, 3);
    try std.testing.expectEqualSlices(u32, &.{ 3, 4, 0, 1, 5, 2 }, order.slots);
}

test "a late sabotage hit expires relative to the original cast" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var slow = status.grow_block;
    slow.kind = .SlowMinusAbilityDurationModel;
    slow.name = "Sabotage";
    slow.frames = 60;
    slow.speed = 0.5;
    var w = try setup(arena.allocator(), &.{layer}, &.{slow});
    var weapon = w.data.weapons[0];
    weapon.activation = .{ .start = 50, .end = 51, .automatic = false, .main_rotation = false, .spin = 0 };
    w.data.weapons = &.{weapon};
    const b = &w.bloons.items[0];
    try status.attach(&w, b, 0, 0, 3);
    try equal(b.elapsed + 10, b.effects[0].expires);
    try equal(@as(?f32, 0.5), b.speed);
    try status.update(&w, 0, b.elapsed + 10, .before_move);
    try expect(b.speed == null);
}

test "phoenix pop cash widens independently of its parent's subtotal" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    const config = @import("../catalog/types/air.zig").Config{ .speed = 1, .turn = 1, .circle = 60 };
    w.data.aircraft = &.{try config.setup(.First, .{}, 0, &.{}, 0)};
    const parent = w.data.weapons[0];
    var child = parent;
    child.air = 0;
    child.slot = @import("../towers/subtower.zig").Phoenix.slot;
    w.data.weapons = &.{ parent, child };
    w.cycles = try w.alloc.dupe(weapons.Cycle, &.{ w.cycles[0], w.cycles[0] });
    w.economy.staging = true;
    try w.economy.pop(&w, 0, 2);
    try w.economy.pop(&w, 1, 0.1);
    w.economy.settle(&w);
    try equal(@as(f64, 2) + @as(f32, 0.1), w.cash);
}

test "a fresh zone entry wins until exit and a MOAB split clears only the continuing actor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var moab = layer;
    moab.moab = true;
    moab.kind = .Moab;
    var w = try setup(arena.allocator(), &.{ moab, layer }, &.{});
    var inner = w.data.zones[0];
    inner.grow = false;
    inner.scale = 0.6;
    var outer = inner;
    outer.radius = 40;
    outer.scale = 0.4;
    w.data.zones = &.{ inner, outer };
    var b = host;
    b.pos.x = 20;
    _ = try bloon.move(&b, &w);
    try equal(0.4, b.zone_scale);
    b.pos.x = 5;
    _ = try bloon.move(&b, &w);
    try equal(0.6, b.zone_scale);
    w.process_list = try w.process_list.clone(w.alloc);
    b.pos.x = 20;
    _ = try bloon.move(&b, &w);
    try equal(0.4, b.zone_scale);
    var sibling = b;
    sibling.id += 1;
    try bloon.degrade(&b, &w, 1, false);
    try bloon.degrade(&sibling, &w, 1, true);
    _ = try bloon.move(&b, &w);
    _ = try bloon.move(&sibling, &w);
    try equal(1, b.zone_scale);
    try equal(0.4, sibling.zone_scale);
    b.pos.x = 50;
    _ = try bloon.move(&b, &w);
    b.pos.x = 20;
    _ = try bloon.move(&b, &w);
    try equal(0.4, b.zone_scale);
}

test "a cascading freeze restores the original charges even when its timer is longer" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var freeze = status.grow_block;
    freeze.kind = .FreezeModel;
    freeze.name = "Ice:Regular:Freeze";
    freeze.speed = 0;
    freeze.frames = 180;
    freeze.layers = 3;
    freeze.cascade = true;
    var brief = freeze;
    brief.frames = 36;
    brief.layers = 1;
    var w = try setup(arena.allocator(), &.{layer}, &.{ freeze, brief });
    const b = &w.bloons.items[0];
    try status.attach(&w, b, 0, 0, 0);
    try status.degrade(&w, b, false, false);
    try equal(2, b.effects[0].layers);
    b.elapsed = 10;
    try status.attach(&w, b, 1, 0, 0);
    try equal(1, b.effects.len);
    try equal(3, b.effects[0].layers);
    try equal(180, b.effects[0].expires);
}

test "repeated glue buffs retain sorted timers without multiplying damage" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var boost = status.grow_block;
    boost.kind = .AddBonusDamagePerHitToBloonModel;
    boost.name = "DamageBoost";
    boost.bonus = 2;
    boost.frames = 120;
    var strip = status.grow_block;
    strip.kind = .RemoveDamageTypeModifierModel;
    strip.name = "DamageTypeModifier";
    strip.strip = 2;
    strip.layers = 1;
    strip.frames = 120;
    var glue = status.grow_block;
    glue.name = "Glue";
    glue.kind = .SlowModel;
    glue.frames = 240;
    glue.glue = 1;
    glue.unique = true;
    glue.cascade = true;
    var w = try setup(arena.allocator(), &.{layer}, &.{ boost, strip, glue });
    const b = &w.bloons.items[0];
    try status.attach(&w, b, 2, 0, 0);
    for (0..2) |_| {
        try status.attach(&w, b, 0, 0, 0);
        try status.attach(&w, b, 1, 0, 0);
        b.elapsed += 60;
    }
    try status.degrade(&w, b, false, false);
    try equal(4, b.effects.len);
    try equal(0, b.effects[3].spec);
    try equal(2, b.bonus);
    try equal(2, b.strip);
    try status.update(&w, 0, 120, .combat);
    try equal(3, b.effects.len);
    try equal(2, b.bonus);
    try equal(2, b.strip);
}

test "preemptive launch consumes each track entry once and alternates only on launch" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var sub = w.data.weapons[0];
    sub.preemptive = 0;
    sub.preemptive_all = true;
    sub.not_before = w.tick + 1;
    w.data.weapons = &.{sub};
    w.preemptive = true;
    for (2..4) |id| {
        var b = host;
        b.id = @intCast(id);
        b.pos.x = -151;
        try w.addBloon(b);
    }
    for (0..3) |i| try rounds.onSpawn(&w, i);
    try equal(0, w.shots.items.len);
    w.tick += 1;
    try weapons.trackEntries(&w);
    try equal(0, w.shots.items.len);
    for (w.bloons.items[1..]) |*b| b.pos.x = -150;
    try weapons.trackEntries(&w);
    try weapons.trackEntries(&w);
    try equal(2, w.shots.items.len);
    try equal(2, w.shots.items[0].target);
    try equal(3, w.shots.items[1].target);
    try equal(-8.5, w.shots.items[0].pos.x);
    try equal(8.5, w.shots.items[1].pos.x);
    try equal(37, w.shots.items[1].height);
}

test "forming spin emits before its first turn and advances through the pause" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var spin = attack;
    spin.continuous = true;
    spin.behaviors = &.{.{ .spin = -6.0000005 }};
    w.data.attacks = &.{spin};
    const cycle = &w.cycles[0];
    cycle.ready = w.tick + 120;
    try weapons.formingSpin(cycle, &w, 0, true);
    try equal(1, w.shots.items.len);
    try equal(0, w.shots.items[0].dir.x);
    for (0..120) |_| {
        w.tick += 1;
        try weapons.formingSpin(cycle, &w, 0, false);
    }
    try equal(1, w.shots.items.len);
    try equal(@as(f32, -726.00006), cycle.spin);
}

const explosion = model.Trigger{
    .kind = .contact,
    .child = 1,
    .at_bloon = true,
    .pass_hits = false,
    .every = 1,
    .count = 1,
    .cooldown = 0,
    .rotation = false,
    .pierce_fraction = 1,
    .duration_fraction = -1,
    .target_position = false,
};

test "Inferno Ring explodes at a surviving victim or at the meteor on a lethal hit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var meteor = attack;
    meteor.projectile_name = "ProjectileModel_FireballProjectile";
    meteor.triggers = &.{explosion};
    w.data.attacks = &.{ meteor, attack };
    w.bloons.items[0].hp = 2;
    w.bloons.items[0].pos.x = 10;
    for (0..2) |i| {
        var shot = boss_shot;
        shot.id = @intCast(i + 1);
        shot.pos.x = 9;
        try damage.strike(&w, &shot, 0);
    }
    try equal(2, w.created.items.len);
    try equal(10, w.created.items[0].pos.x);
    try equal(9, w.created.items[1].pos.x);
}

test "a spent payload that ignores pierce exhaustion still emits on expiry" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var expiry = explosion;
    expiry.kind = .expire;
    var payload = attack;
    payload.behaviors = &.{.{ .keep_empty = true }};
    payload.triggers = &.{expiry};
    w.data.attacks = &.{ payload, attack };
    var shot = boss_shot;
    shot.ttl = 2;
    shot.pierce = 0;
    try projectile.travel(&shot, &w);
    try equal(0, w.created.items.len);
    try projectile.travel(&shot, &w);
    try equal(1, w.created.items.len);
}

test "preemptive expiry binds a reserved replacement without moving to it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var w = try setup(arena.allocator(), &.{layer}, &.{});
    var expiry = explosion;
    expiry.kind = .expire;
    var missile = attack;
    missile.follow_target = true;
    missile.triggers = &.{expiry};
    var payload = attack;
    payload.only_target = true;
    w.data.attacks = &.{ missile, payload };
    w.bloons.items[0].hp = 0;
    var shot = boss_shot;
    shot.target = 42;
    shot.motion.emission_target = .{ .id = shot.target, .slot = 0 };
    shot.ttl = 1;
    shot.pos.x = 12;
    try projectile.travel(&shot, &w);
    try equal(1, w.created.items.len);
    try equal(host.id, w.created.items[0].target);
    try equal(12, w.created.items[0].pos.x);
}
