//! Offline, end-to-end audit of map assembly and scripted state. Each map
//! uses the same solo settings and tower projection. Its geometry, placement
//! mask, routing, compiled catalog and match are rebuilt independently.
const std = @import("std");
const data = @import("assets/data.zig");
const assets = @import("assets.zig");
const preset = @import("assets/preset.zig");
const scene = @import("assets/scene.zig");
const out = @import("assets/output.zig");
const ingest = @import("ingest.zig");
const sim = @import("sim/match.zig");
const maps = @import("maps/maps.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Text = []const u8;
const line = @import("offline/rollout.zig").line;

const Boss = struct {
    kind: enum { ordinary, forced, tagged },
    lane: u32,
    distance: f32,
    alternate: ?u32 = null,
    after_entry: ?u32 = null,
};

const Report = struct {
    boss: ?Boss = null,
    map: Text,
    paths: usize,
    obstacles: usize,
    events: usize,
    purchases: u32 = 0,
    interactions: u32 = 0,
    gizmos: u32 = 0,
    trains: u32 = 0,
    released: bool = false,
    powerDamage: u64 = 0,
    chips: u32 = 0,
    suspended: u32 = 0,
    upgrades: usize = 0,
    charged: u32 = 0,
    unlocks: u32 = 0,
    shots: u32 = 0,
    placed: u32 = 0,
    moves: u32 = 0,
    stunned: u32 = 0,
    bonuses: u32 = 0,
    plots: u32 = 0,
    bills: u32 = 0,
    fired: u32 = 0,
    junction_rounds: u32 = 0,
    observed_lanes: u32 = 0,
    other_lanes: u32 = 0,
    alternate_lanes: u32 = 0,
    unmodified_rounds: u32 = 0,
    rounds: u32 = 0,
    ticks: u32 = 0,
    changed: bool = false,
};

fn fingerprint(m: *sim.Match) !u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(try @import("replay/observe.zig").state(m));
    const terrain = m.data().setup.terrain;
    for (m.maps.events) |e| {
        h.update(std.mem.asBytes(&e.flags));
        h.update(std.mem.asBytes(&e.count));
        h.update(std.mem.asBytes(&e.active));
    }
    h.update(std.mem.asBytes(&m.maps.moab_due));
    h.update(std.mem.asBytes(&m.maps.boss_due));
    for (m.maps.motion.animations) |*anim| {
        h.update(std.mem.asBytes(&anim.current));
        h.update(std.mem.asBytes(&anim.destination));
        h.update(std.mem.asBytes(&anim.spins));
        h.update(std.mem.sliceAsBytes(anim.ending));
    }
    h.update(std.mem.asBytes(&m.maps.fire.next));
    h.update(std.mem.asBytes(&m.maps.gizmos.due));
    h.update(std.mem.asBytes(&m.maps.gizmos.speed));
    h.update(std.mem.asBytes(&m.maps.gizmos.trains));
    h.update(std.mem.asBytes(&m.maps.power.due));
    h.update(std.mem.asBytes(&m.maps.power.hits));
    h.update(std.mem.asBytes(&m.maps.power.placed));
    if (m.maps.power.device) |actor| {
        h.update(std.mem.asBytes(&actor.active));
        h.update(std.mem.asBytes(&actor.level));
        h.update(std.mem.asBytes(&actor.fire));
        h.update(std.mem.asBytes(&actor.hook));
    }
    for (m.maps.fire.counters) |c| {
        h.update(std.mem.asBytes(&c.count));
        h.update(std.mem.asBytes(&c.triggered));
    }
    for (m.data().setup.paths) |*p| {
        h.update(std.mem.asBytes(&p.enabled));
        for (p.effects) |*effect| {
            h.update(std.mem.asBytes(&effect.immune));
            h.update(std.mem.asBytes(&effect.moab_immune));
            h.update(std.mem.asBytes(&effect.moab_scale));
        }
    }
    if (m.world) |*world| if (m.active) {
        h.update(std.mem.sliceAsBytes(world.junctions));
        for (world.shots.items) |*p| {
            h.update(std.mem.asBytes(&p.pos));
            h.update(std.mem.asBytes(&p.attack));
            h.update(std.mem.asBytes(&p.ttl));
        }
        for (world.bloons.items) |*b| {
            h.update(std.mem.asBytes(&b.path));
            h.update(std.mem.asBytes(&b.distance));
            h.update(std.mem.asBytes(&b.track_speed));
            h.update(std.mem.asBytes(&b.invulnerable));
        }
    };
    for (terrain.areas) |a| h.update(std.mem.sliceAsBytes(a.outer.edges));
    for (terrain.walls) |wall| h.update(std.mem.sliceAsBytes(wall.edges));
    h.update(std.mem.sliceAsBytes(terrain.circles));
    return h.final();
}

// Cross-check both action vocabularies against the map interaction list.
// A controller command must also resolve to the right visible object.
fn checkOffers(m: *sim.Match) !void {
    if (m.maps.sales.len + m.maps.controls.len == 0) return;
    for ([_]bool{ false, true }) |companion| {
        const v = try @import("offline/tactical.zig").View.read(m, .{ .controllerOnly = companion });
        const core = v.core;
        var expected = maps.offers(m);
        const offset = core.count - v.argument_count;
        for (core.actions[offset..core.count], v.arguments[0..v.argument_count]) |action, args| {
            if (action.op != @backingInt(sim.Op.gizmo) and action.op != @backingInt(sim.Op.remove)) continue;
            const offer = while (expected.next()) |item| {
                if (!companion or !item.offline_only) break item;
            } else return error.UnexpectedMapOffer;
            if (offer.id != action.id or @backingInt(offer.op) != action.op or
                (args.controller != 0) == offer.offline_only) return error.MapOfferMismatch;
            if (args.object < 0 or args.object >= @as(f32, @floatFromInt(v.object_count))) return error.MissingMapObject;
            const row = v.objects[@as(usize, @intFromFloat(args.object))];
            if (row.usable == 0 or row.price != offer.price or row.x != offer.pos.x or row.y != offer.pos.y) return error.MapObjectMismatch;
        }
        while (expected.next()) |item| if (!companion or !item.offline_only) return error.MissingMapOffer;
    }
}

fn buy(m: *sim.Match, result: *Report) !void {
    var n: usize = 0;
    while (n < m.maps.sales.len + m.maps.controls.len) : (n += 1) {
        var it = maps.offers(m);
        const o = it.next() orelse return;
        const q = sim.Action{ .op = @backingInt(o.op), .id = o.id };
        const before = m.cash;
        if (o.price > 0) {
            m.cash = o.price - 1;
            const hash = try fingerprint(m);
            if (m.apply(q)) |_| return error.AcceptedUnfundedRemoval else |err| if (err != error.InsufficientCash) return err;
            if (try fingerprint(m) != hash) return error.MutatedOnRejection;
            m.cash = before;
        }
        try m.apply(q);
        if (m.cash != before - o.price) return error.IncorrectRemovalCharge;
        result.bills += @intFromFloat(o.price);
        if (o.op == .gizmo) {
            for (m.data().maps.controls) |c| if (c.id == o.id and c.kind == .gizmo) {
                result.gizmos += 1;
            };
            result.interactions += 1;
            continue;
        }
        result.purchases += 1;
        if (m.apply(q)) |_| return error.AcceptedDuplicateRemoval else |err| if (err != error.UnavailableObstacle) return err;
    }
}

// Probe the real placement and binding pipeline on mutable surfaces.
fn occupy(m: *sim.Match, result: *Report) !void {
    const spec = &m.data().maps;
    if (spec.freeze == null and !spec.buffed and spec.motions.len == 0) return;
    for (m.data().shop, 0..) |shop, s| {
        if (!std.mem.eql(u8, shop.name, "DartMonkey") or !shop.available) continue;
        const index: u32 = @intCast(s);
        for (m.data().setup.terrain.areas, 0..) |area, i| {
            var relevant = spec.freeze != null;
            if (spec.buffed and !std.meta.eql(spec.regions[i].buff, maps.Buff{})) relevant = true;
            for (spec.motions) |motion| if (std.mem.findScalar(u32, motion.regions, @intCast(i)) != null) {
                relevant = true;
            };
            if (!relevant) continue;
            const b = area.outer.bounds;
            var x = @max(-145, b[0] + 4);
            scan: while (x < @min(145, b[2])) : (x += 3) {
                var y = @max(-110, b[1] + 4);
                while (y < @min(110, b[3])) : (y += 3) {
                    const p = @import("core/track.zig").Vec{ .x = x, .y = y };
                    if (!area.inside(p)) continue;
                    const loc = m.canBuy(index, p) catch continue;
                    const fake = sim.Tower{ .id = -1, .shop = index, .profile = shop.base, .pos = p, .terrain = loc, .worth = 0 };
                    if (maps.regionAt(m, &fake) != @as(u32, @intCast(i))) continue;
                    try m.apply(.{ .op = @backingInt(sim.Op.place), .shop = index, .pos = p });
                    const t = &m.towers.items[m.towers.items.len - 1];
                    if (!std.meta.eql(t.area_bonus, maps.Buff{})) result.bonuses += 1;
                    result.placed += 1;
                    if (result.placed >= 4 or spec.freeze != null) return;
                    break :scan;
                }
            }
        }
    }
}

const Vec = @import("core/track.zig").Vec;
fn buyNear(m: *sim.Match, result: *Report, name: Text, area: ?u32, center: Vec) !i64 {
    const d = m.data();
    const index: u32 = for (d.shop, 0..) |q, i| {
        if (q.available and std.mem.eql(u8, q.name, name)) break @intCast(i);
    } else return error.ProbeTowerUnavailable;
    const region = if (area) |i| d.maps.regions[i].area else null;
    const b = if (region) |r| r.outer.bounds else [4]f32{ -145, -110, 145, 110 };
    const at = if (region != null) Vec{ .x = (b[0] + b[2]) * 0.5, .y = (b[1] + b[3]) * 0.5 } else center;
    var candidate: ?Vec = null;
    var best: f32 = 1e8;
    var x = @max(-149, b[0]);
    const step: f32 = if (region != null) 0.5 else 2;
    while (x < @min(149, b[2])) : (x += step) {
        var y = @max(-115, b[1]);
        while (y < @min(115, b[3])) : (y += step) {
            const p = Vec{ .x = x, .y = y };
            const distance = p.sub(at).len2();
            if (distance >= best) continue;
            if (region) |r| if (!r.inside(p)) continue;
            _ = m.canBuy(index, p) catch continue;
            candidate = p;
            best = distance;
        }
    }
    const p = candidate orelse {
        std.log.err("{s} missing {s} placement at ({d:.1},{d:.1})", .{ d.map, name, at.x, at.y });
        return error.ProbePlacementUnavailable;
    };
    try m.apply(.{ .op = @backingInt(sim.Op.place), .shop = index, .pos = p });
    result.placed += 1;
    return m.towers.items[m.towers.items.len - 1].id;
}

fn upgrade(m: *sim.Match, id: i64, path: u32, tier: u32) !void {
    for (0..tier) |_| try m.apply(.{ .op = @backingInt(sim.Op.upgrade), .id = id, .path = path });
}

// Wait for all of OneTwoTree's lots to open. Each placement branch
// tests the normal class, footprint and discount checks in isolation.
fn plots(m: *sim.Match, result: *Report) !void {
    const d = m.data();
    if (!d.maps.buffed or result.plots != 0 or m.phase != .playing) return;
    for (d.maps.regions, m.maps.modes) |region, mode| {
        if (region.buff.hero or (!std.meta.eql(region.buff, maps.Buff{}) and mode != .original)) return;
    }
    next: for (d.maps.regions, 0..) |region, i| {
        const buff = region.buff;
        if (std.meta.eql(buff, maps.Buff{})) continue;
        const b = region.area.outer.bounds;
        const rule = d.surfaces[i];
        for (d.shop, 0..) |item, j| {
            if (!item.available or rule.types & rule.allowed & (@as(u64, 1) << @intCast(j)) == 0) continue;
            const shop: u32 = @intCast(j);
            var x = @max(-149, b[0]);
            while (x < @min(149, b[2])) : (x += 1) {
                var y = @max(-115, b[1]);
                while (y < @min(115, b[3])) : (y += 1) {
                    const p = Vec{ .x = x, .y = y };
                    if (!region.area.inside(p) or !std.meta.eql(maps.bonus(m, p, shop), buff)) continue;
                    _ = m.canBuy(shop, p) catch continue;
                    const branch = try m.fork();
                    defer branch.destroy();
                    try branch.apply(.{ .op = @backingInt(sim.Op.place), .shop = shop, .pos = p });
                    const t = &branch.towers.items[branch.towers.items.len - 1];
                    if (maps.regionAt(branch, t) != @as(u32, @intCast(i)) or !std.meta.eql(t.area_bonus, buff)) return error.IncorrectAreaBuff;
                    if (buff.discount > 0) {
                        const factor = 1 - buff.discount;
                        const roundEven = @import("catalog/model.zig").roundEven;
                        if (m.cash - branch.cash != roundEven(item.paid * factor / 5) * 5) return error.IncorrectAreaPrice;
                        const upgrade_cost = branch.upgradeOffer(t, 0) orelse return error.NoDiscountedUpgrade;
                        if (upgrade_cost.cost != roundEven(upgrade_cost.base * factor / 5) * 5) return error.IncorrectAreaUpgrade;
                    }
                    result.plots += 1;
                    continue :next;
                }
            }
        }
        std.log.err("{s} has no probe site for area {d} at ({d:.1},{d:.1})", .{ d.map, i, b[0], b[1] });
        return error.MissingPlot;
    }
}

fn heroZones(m: *sim.Match, result: *Report) !void {
    for (m.data().maps.regions, 0..) |region, i| {
        const buff = region.buff;
        if (!buff.hero) continue;
        const branch = try m.fork();
        defer branch.destroy();
        const id = try buyNear(branch, result, "PatFusty", @intCast(i), .{});
        try branch.start();
        const t = branch.tower(id) orelse return error.MissingAreaHero;
        if (!std.meta.eql(t.area_bonus, buff) or (buff.camo and !t.camo) or t.xp != buff.xp or t.cooldown != buff.cooldown - 1) return error.MissingHeroAreaBuff;
        if (buff.range != 0 and t.range <= branch.profile(t).range) return error.MissingHeroAreaRange;
        result.bonuses += 1;
    }
}

// The dark lotus event requires the actual TCBOO transformation, which
// completes after the upgrade. Both sets of sacrifices must exceed the
// per-class investment threshold and both partners must survive until then.
fn darkLotus(m: *sim.Match, result: *Report, area: u32, event: usize) !void {
    const branch = try m.fork();
    defer branch.destroy();
    const id = try buyNear(branch, result, "SuperMonkey", area, .{});
    try upgrade(branch, id, 0, 3);
    const center = branch.tower(id).?.pos;
    const names = [_]Text{ "BombShooter", "DartlingGunner", "WizardMonkey", "EngineerMonkey" };
    const paths = [_]u32{ 0, 0, 1, 1 };
    for (3..5) |n| {
        for (names[0..n], paths[0..n]) |name, path| {
            const material = try buyNear(branch, result, name, null, center);
            try upgrade(branch, material, path, 5);
        }
        if (n == 4) {
            const far: Vec = .{ .x = if (center.x > 0) -145 else 145, .y = if (center.y > 0) -110 else 110 };
            for (1..3) |path| {
                const partner = try buyNear(branch, result, "SuperMonkey", null, far);
                try upgrade(branch, partner, @intCast(path), 5);
            }
        }
        try upgrade(branch, id, 0, 1);
        if (n == 3) {
            try branch.start();
            try branch.advance(1, false);
        }
    }
    const t = branch.tower(id) orelse return error.MissingVengefulTemple;
    if (!t.temple.pending or branch.maps.events[event].count != 0) return error.InvalidTransformation;
    try branch.advance(t.temple.until -| branch.clock + 1, false);
    if (!branch.tower(id).?.temple.vengeful or branch.maps.events[event].count != 1) return error.UntriggeredDarkLotus;
    for (branch.data().maps.events[event].steps) |q| if (q.kind == .replace) {
        for (branch.data().maps.events[q.target].steps) |shot| if (shot.kind == .fire) {
            if (branch.maps.fire.pending[shot.target].replacement != q.period) return error.MissingLotusProjectile;
            result.unlocks += 1;
        };
    };
}

// Exercise conditional controls on a separate branch. Expensive T5
// deployments should not suppress the main lane coverage probe.
fn towerGates(m: *sim.Match, result: *Report) !void {
    for (m.data().maps.events, 0..) |event, i| {
        if (!event.once) continue;
        for (event.triggers) |t| {
            if (t.kind != .tower) continue;
            if (t.tcboo) {
                try darkLotus(m, result, t.area orelse return error.MissingTempleArea, i);
                break;
            }
            if (std.mem.eql(u8, t.tower, "Mermonkey") and event.all) {
                const door = for (event.steps) |q| {
                    if (q.kind == .control and q.enabled) break q.target;
                } else return error.NoDoorControl;
                const branch = try m.fork();
                defer branch.destroy();
                const click = sim.Action{ .op = @backingInt(sim.Op.gizmo), .id = m.data().maps.controls[door].id };
                for (0..3) |path| {
                    if (branch.maps.dynamic()) return error.PrematureDoorUnlock;
                    if (branch.apply(click)) |_| return error.PrematureDoorUnlock else |err| if (err != error.UnavailableGizmo) return err;
                    const id = try buyNear(branch, result, t.tower, null, .{});
                    try upgrade(branch, id, @intCast(path), 5);
                }
                if (branch.maps.events[i].count != 1) return error.UntriggeredDoor;
                try branch.apply(click);
                if (!branch.maps.dynamic()) return error.UnopenedDoor;
                result.interactions += 1;
                result.unlocks += 1;
                break;
            }
            if (std.mem.eql(u8, t.tower, "SuperMonkey") and t.area != null) {
                const branch = try m.fork();
                defer branch.destroy();
                const id = try buyNear(branch, result, t.tower, t.area, .{});
                try upgrade(branch, id, 0, 5);
                if (branch.maps.events[i].count != 1) return error.UntriggeredLotus;
                for (event.steps) |q| if (q.kind == .reduce) {
                    if (branch.maps.events[q.target].reduction != q.period) return error.IncorrectLotusCooldown;
                    result.unlocks += 1;
                };
                for (branch.maps.fire.pending) |p| if (p.replacement != null) return error.PrematureDarkLotus;
                break;
            }
        }
    }
}

fn special(m: *sim.Match, result: *Report) !void {
    const spec = &m.data().maps;
    if (spec.power) |q| {
        if (q.chip) |chip| {
            const marker = Vec{ .x = chip.position[0], .y = chip.position[1] };
            const id = try buyNear(m, result, "MortarMonkey", null, marker);
            try m.apply(.{ .op = @backingInt(sim.Op.aim), .id = id, .pos = marker, .points = 1 });
        }
        if (q.crypt) |crypt| {
            const names = [_]Text{ "DartMonkey", "SniperMonkey", "WizardMonkey", "EngineerMonkey" };
            const temple = try buyNear(m, result, "SuperMonkey", crypt.cells[5], .{});
            for (names, 0..) |name, i| {
                _ = try buyNear(m, result, name, crypt.graves[i], .{});
                const id = try buyNear(m, result, name, crypt.cells[i], .{});
                try upgrade(m, id, 0, 5);
            }
            try upgrade(m, temple, 0, 4);
            if (!m.maps.power.placed or m.tower(temple) != null) return error.UntriggeredCrypt;
        }
    }
    for (spec.events) |event| for (event.steps) |step| if (step.kind == .pause and step.enabled) {
        _ = try buyNear(m, result, "MonkeySub", step.target, .{});
        return;
    };
    if (m.maps.fire.counters.len > 0) {
        const center = m.maps.fire.counters[0].pos;
        const id = try buyNear(m, result, "TackShooter", null, center);
        try upgrade(m, id, 2, 5);
        try upgrade(m, id, 0, 2);
        const primary = try buyNear(m, result, "BoomerangMonkey", null, center);
        try upgrade(m, primary, 0, 5);
        try upgrade(m, primary, 2, 2);
        const village = try buyNear(m, result, "MonkeyVillage", null, center);
        try upgrade(m, village, 1, 3);
        try upgrade(m, village, 0, 2);
    }
}

// On maps with a pre-round switch the default path disappears after
// completing the sequence. Preserve the start state and probe both routes.
fn unmodified(m: *sim.Match, result: *Report, limit: u32, seen: []bool) !void {
    const d = m.data();
    if (!d.split.switchable) return;
    for (d.maps.controls) |c| {
        if (c.kind == .sequence) break;
    } else return;
    const branch = try m.fork();
    defer branch.destroy();
    while (result.unmodified_rounds < @min(limit, 40)) {
        try branch.start();
        try branch.advance(30000, true);
        if (branch.active or branch.phase == .defeat) return error.DefaultRouteDidNotFinish;
        for (branch.world.?.data.paths, 0..) |path, i| {
            if (path.active) seen[i] = true;
        }
        result.unmodified_rounds += 1;
    }
}

// Post-round movement starts on the next absolute tick. A mid-spin
// fork must retain the remaining animation, including while combat is idle.
fn checkGear(m: *sim.Match) !void {
    for (m.data().maps.motions) |q| {
        if (q.duration == 0) continue;
        const branch = try m.fork();
        defer branch.destroy();
        const frames: u32 = @intFromFloat(q.duration * 60);
        try branch.advance(frames / 2, false);
        if (!branch.maps.motion.moving) return error.PrematureGearStop;
        const split = try branch.fork();
        defer split.destroy();
        try branch.advance(frames - frames / 2, false);
        try split.advance(frames - frames / 2 - 1, false);
        if (!split.maps.motion.moving) return error.PrematureGearStop;
        try split.advance(1, false);
        if (branch.maps.motion.moving or split.maps.motion.moving or split.clock != m.clock or try fingerprint(branch) != try fingerprint(split)) return error.GearForkDiverged;
        const pivot = Vec{ .x = q.pivot[0], .y = q.pivot[1] };
        const angle = q.rotation * @import("core/track.zig").radians;
        for (m.towers.items) |*t| {
            if (maps.regionAt(m, t) != q.regions[0]) continue;
            const v = t.pos.sub(pivot);
            const expected = Vec{ .x = v.x * @cos(angle) - v.y * @sin(angle), .y = v.y * @cos(angle) + v.x * @sin(angle) };
            if (branch.tower(t.id).?.pos.sub(pivot).sub(expected).len2() > 0.0001) return error.IncorrectGearAngle;
        }
        return;
    }
}

// Include all downstream choices, independently of current enabled
// flags. Boss-only lanes and unused scene geometry are tracked separately.
fn markOrdinary(paths: []const @import("core/track.zig").Path, reached: []bool, id: u32) void {
    if (reached[id]) return;
    reached[id] = true;
    for (paths[id].next) |edge| markOrdinary(paths, reached, edge.id);
}

fn exercise(m: *sim.Match, limit: u32) !Report {
    const d = m.data();
    var result = Report{ .map = d.map, .paths = d.setup.paths.len, .obstacles = d.maps.obstacles.len, .events = d.maps.events.len };
    const initial = try fingerprint(m);
    // The artificial funds and shield permit every standard round to run
    // without a policy. Prices, actor availability and sales remain real.
    m.shield = 1e8;
    m.cash = 1e8;
    var baseline: [1024]bool = @splat(false);
    try unmodified(m, &result, limit, &baseline);
    try checkOffers(m);
    try buy(m, &result);
    try towerGates(m, &result);
    try heroZones(m, &result);
    try plots(m, &result);
    // Keep a wave unopposed for the junction probe before placing
    // high-tier towers that can clear an entire entrance.
    if (m.maps.fire.counters.len == 0) {
        try occupy(m, &result);
        try special(m, &result);
    }
    var observed: [1024]bool = @splat(false);
    while (result.rounds < limit and m.phase == .playing) {
        const before = if (m.towers.items.len != 0) m.towers.items[0].pos else null;
        try m.start();
        if (d.maps.gizmos.len > 0) try buy(m, &result);
        if (m.maps.power.due != @import("catalog/model.zig").none) {
            const slot = d.maps.power.?.shop;
            const shape = d.shop[slot].shape;
            if (shape.radius > 0 and !shape.nonblocking and !m.occupied(slot, m.maps.power.position, -1)) return error.MissingReleaseFootprint;
        }
        for (m.towers.items) |*t| if (maps.blocked(m, t)) {
            result.stunned += 1;
            for (m.world.?.data.weapons[0..m.world.?.data.firing]) |weapon| {
                if (weapon.owner == t.id and weapon.muted_until != @import("catalog/model.zig").none) return error.ActiveFrozenTower;
            }
        };
        for (m.world.?.data.schedule) |q| if (m.data().setup.paths[q.path].previous.len != 0) return error.InteriorSpawn;
        if (result.rounds == 0 or (m.number == 40 and d.split.moab.len != 0) or (m.number == 10 and d.maps.power != null)) {
            try m.advance(if (d.split.connected or m.number == 10) 600 else 30, true);
            if (m.active) {
                const branch = try m.fork();
                defer branch.destroy();
                if (try fingerprint(m) != try fingerprint(branch)) return error.MapForkDiverged;
                try branch.advance(30000, true);
                try m.advance(30000, true);
                if (try fingerprint(m) != try fingerprint(branch)) return error.MapForkDiverged;
            }
        } else try m.advance(30000, true);
        if (m.active or m.phase == .defeat) return error.MapRoundDidNotFinish;
        if (result.rounds == 0) try checkGear(m);
        if (m.world) |*world| {
            for (world.data.paths, 0..) |path, j| if (path.active) {
                observed[j] = true;
            };
            for (world.junctions) |cursor| for (cursor.outbound) |count| {
                if (count != 0) result.junction_rounds += 1;
            };
        }
        if (before) |pos| if (m.towers.items.len != 0 and m.towers.items[0].pos.sub(pos).len2() > 0.01) {
            result.moves += 1;
        };
        result.rounds += 1;
        if (result.rounds == 1 and m.maps.fire.counters.len != 0 and limit > 1) {
            try occupy(m, &result);
            try special(m, &result);
        }
        for (m.towers.items) |t| if (t.suspended_by != null) {
            result.suspended += 1;
        };
        try buy(m, &result);
        try plots(m, &result);
    }
    if (result.rounds != @min(limit, d.end - d.start + 1)) return error.MissingMapRound;
    var ordinary: [1024]bool = @splat(false);
    for (d.split.lanes) |id| markOrdinary(d.setup.paths, &ordinary, id);
    if (d.split.prime) |id| markOrdinary(d.setup.paths, &ordinary, id);
    for (0..result.paths) |i| {
        if (!ordinary[i]) result.other_lanes += 1 else if (observed[i]) result.observed_lanes += 1 else if (baseline[i]) result.alternate_lanes += 1 else if (result.rounds >= 100) return error.UnreachedLane;
    }
    if (result.rounds > 0 and d.split.connected and result.junction_rounds == 0 and result.observed_lanes > 1) return error.NoRouteTransition;
    if (d.maps.motions.len > 0 and result.placed > 0 and result.rounds >= 2 and result.moves == 0) return error.PlatformLeftTower;
    if (d.maps.freeze != null and result.placed > 0 and result.rounds > 10 and result.stunned == 0) return error.FreezeNotApplied;
    result.changed = m.maps.dynamic();
    result.trains = m.maps.gizmos.trains;
    result.released = m.maps.power.placed;
    result.chips = m.maps.power.hits;
    if (m.maps.power.device) |actor| result.upgrades = actor.level;
    if (d.maps.power) |q| {
        for (m.towers.items) |t| if (t.shop == q.shop) {
            result.powerDamage += t.damage;
        };
        if (result.rounds >= 10 and !result.released) return error.MapTowerNotReleased;
        if (result.rounds >= 60 and result.powerDamage == 0) return error.MapTowerInactive;
        if (q.device) |spec| if (result.rounds >= 10 and spec.upgrades.len != result.upgrades) return error.MissingStatueUpgrades;
        if (q.chip) |chip| if (result.rounds >= 10 and result.chips != chip.required) return error.IncompleteMortarHits;
    }
    for (m.maps.fire.counters) |c| result.charged += m.maps.events[c.event].count;
    if (result.rounds >= 60 and m.maps.fire.counters.len > 0 and
        (result.interactions == 0 or result.charged < m.maps.fire.counters.len)) return error.NoPortalCharge;
    if (result.rounds >= 100 and d.maps.buffed and result.plots == 0 and result.bonuses == 0) return error.NoBuffedSite;
    if (result.rounds >= 60) for (d.maps.events) |event| for (event.steps) |step| {
        if (step.kind == .pause and step.enabled and result.suspended == 0) return error.MissingSuspension;
    };
    result.shots = m.next_shot -| d.setup.next_shot;
    result.ticks = m.tick;
    for (m.maps.events) |e| result.fired += e.count;
    try m.reset(null);
    if (try fingerprint(m) != initial) return error.MapResetDiverged;
    return result;
}

// One actual boss and two ordinary emissions, with and without any
// pre-round route switch. A boss is independent of the ordinary index.
fn bossStart(a: Allocator, m: *sim.Match) !Boss {
    try m.start();
    try m.advance(1, false);
    const w = &m.world.?;
    const d = m.data();
    for (d.maps.events, m.maps.events) |event, state| for (event.triggers) |t| {
        if (t.kind == .boss and state.count != 1) return error.UntriggeredBossPath;
    };
    const groups = d.rounds[0].groups;
    if (groups.len != 2 or w.data.schedule.len != 3) return error.BadBossProbe;
    const baseline = try @import("sim/schedule.zig").Schedule.build(a, d.split, w.data.paths, w.data.layers, 1, groups[1..], 0);
    for (baseline.entries, w.data.schedule[1..]) |before, after| {
        if (before.path != after.path or before.layer != after.layer) return error.BossShiftedOrdinarySpawn;
    }
    for (w.bloons.items) |b| {
        if (!w.data.layers[b.layer].is_boss) continue;
        const lane = w.data.schedule[0].path;
        const path = w.data.paths[lane];
        // Ravine's first junction is less than 40 units from spawn.
        const position = w.data.paths[b.path];
        const distance = position.before + b.distance - position.spawn;
        const expected: f32 = if (std.mem.eql(u8, d.map, "ProtectTheYacht")) 10 else 40;
        if (path.boss_spawn != expected or @abs(distance - expected) > 2) return error.IncorrectBossDistance;
        const forced = d.split.boss_override;
        if (forced) |id| {
            if (lane != id) return error.IgnoredBossOverride;
        } else if (d.split.boss_tags.len != 0) {
            if (!path.enabled or std.mem.findScalar(u32, d.split.boss_tags, lane) == null) return error.IgnoredBossTag;
        }
        return .{ .kind = if (forced != null) .forced else if (d.split.boss_tags.len != 0) .tagged else .ordinary, .lane = lane, .distance = expected, .after_entry = if (lane != b.path) b.path else null };
    }
    return error.BossDidNotSpawn;
}
fn bossExercise(a: Allocator, m: *sim.Match) !Report {
    const d = m.data();
    var result = Report{ .map = d.map, .paths = d.setup.paths.len, .obstacles = d.maps.obstacles.len, .events = d.maps.events.len };
    var other: ?u32 = null;
    if (d.split.boss_tags.len > 1) {
        const switched = try m.fork();
        defer switched.destroy();
        switched.cash = 1e8;
        try buy(switched, &result);
        other = (try bossStart(a, switched)).lane;
    }
    var route = try bossStart(a, m);
    if (route.lane == other) return error.UnchangedBossLane;
    route.alternate = other;
    result.boss = route;
    result.ticks = m.tick;
    return result;
}

fn check(a: Allocator, base: *const assets.Graph, g: *const data.Game, raw: *const data.Scene, options: preset.Options, models: out.Node, limit: u32) !Report {
    var setup = try preset.Setup.load(a, base, g, raw, options);
    if (options.hero != null or options.knowledge.len != 0 or setup.models.get("routing").get("script").get("power").exists()) {
        try @import("assets/compiler.zig").populate(a, base, &setup);
    } else {
        for ([_]Text{ "towers", "degrees", "unresolved" }) |key| if (models.has(key)) try out.put(a, &setup.models, key, models.get(key));
    }
    const compiled = try ingest.compile(a, setup.snapshot, setup.models);
    const archive = try ingest.encode(a, &compiled);
    defer std.heap.page_allocator.free(archive);
    const catalog = try ingest.archive.open(archive);
    defer catalog.release();
    const m = try sim.Match.create(catalog, null);
    defer m.destroy();
    var report = if (options.wave_overrides != null) try bossExercise(a, m) else try exercise(m, limit);
    report.map = options.map;
    return report;
}

const Job = struct {
    map: Text,
    result: ?Report = null,
    failure: ?anyerror = null,
};

// Game, Graph and the ordinary tower projection are read-only. Only a
// fixed-size Report leaves a worker arena, so memory scales with jobs.
const Queue = struct {
    io: Io,
    game: Io.Dir,
    g: *const data.Game,
    base: *const assets.Graph,
    options: preset.Options,
    models: out.Node,
    limit: u32,
    jobs: []Job,
    next: std.atomic.Value(usize) = .init(0),

    fn one(q: *const Queue, tmp: Allocator, name: Text) !?Report {
        const raw = try data.Scene.load(tmp, q.io, q.game, q.g, name);
        if (std.mem.eql(u8, name, "BaseEditorMap")) {
            const preview = try scene.Map.load(tmp, &raw, name, false);
            if (preview.lanes.items.len == 0) return null;
        }
        var options = q.options;
        options.map = name;
        if (options.wave_overrides == null) {
            if (std.mem.eql(u8, name, "AncientPortal")) options.hero = "PatFusty";
            if (std.mem.eql(u8, name, "LotusIsland")) options.knowledge = &.{"ThereCanBeOnlyOne"};
        }
        return try check(tmp, q.base, q.g, &raw, options, q.models, q.limit);
    }

    fn work(q: *Queue) void {
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        while (true) {
            const i = q.next.fetchAdd(1, .monotonic);
            if (i >= q.jobs.len) return;
            defer _ = scratch.reset(.retain_capacity);
            const job = &q.jobs[i];
            job.result = q.one(scratch.allocator(), job.map) catch |err| {
                job.failure = err;
                continue;
            };
        }
    }

    fn run(q: *Queue, concurrency: usize) void {
        var threads: [7]std.Thread = undefined;
        var n: usize = 0;
        while (n + 1 < @min(q.jobs.len, concurrency, threads.len + 1)) : (n += 1) {
            threads[n] = std.Thread.spawn(.{ .stack_size = 8 * 1024 * 1024 }, work, .{q}) catch break;
        }
        q.work();
        for (threads[0..n]) |t| t.join();
    }
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 3) return error.InvalidArguments;
    const game = try Io.Dir.cwd().openDir(io, args[2], .{});
    defer game.close(io);
    const g = try data.Game.load(a, io, game);
    const base = try assets.models(a, io, args[1], game);
    var buf: [65536]u8 = undefined;
    var file: Io.File.Writer = .init(.stdout(), io, &buf);
    const w = &file.interface;
    const reverse = args.len > 3 and std.mem.eql(u8, args[3], "Reverse");
    if (args.len > 3 and !reverse and !std.mem.eql(u8, args[3], "Standard")) return error.InvalidMode;
    const limit = if (args.len > 4) try std.fmt.parseInt(u32, args[4], 10) else 60;
    if (limit == 0 or limit > 100) return error.InvalidRoundCount;
    const workers = args.len > 5 and std.mem.eql(u8, args[5], "--jobs");
    if (workers and args.len < 7) return error.InvalidJobs;
    const concurrency = if (workers) try std.fmt.parseInt(usize, args[6], 10) else 1;
    if (concurrency == 0 or concurrency > 8) return error.InvalidJobs;
    const flags = args[if (workers) 7 else @min(args.len, 5)..];
    const probe_boss = flags.len > 0 and std.mem.eql(u8, flags[0], "--boss");
    const names = flags[@intFromBool(probe_boss)..];
    for (names) |name| {
        for (g.maps) |entry| {
            if (std.mem.eql(u8, name, entry.name)) break;
        } else return error.UnknownMap;
    }
    var options = preset.Options{ .map = "Resort", .seed = 42, .end_round = @max(60, limit), .mode = if (reverse) "Reverse" else "Standard" };
    if (probe_boss) {
        if (limit != 1) return error.BossProbeUsesOneRound;
        options.end_round = 1;
        options.wave_overrides = try out.node(a, .{.{ .round = 1, .groups = .{ .{ .bloon = "Bloonarius1", .count = 1, .start = 0, .end = 0 }, .{ .bloon = "Red", .count = 2, .start = 3, .end = 6 } } }});
    }
    var ref = try preset.Setup.load(a, &base, &g, &try data.Scene.load(a, io, game, &g, options.map), options);
    try @import("assets/compiler.zig").populate(a, &base, &ref);
    var jobs: std.ArrayList(Job) = .empty;
    for (g.maps) |entry| {
        if (names.len != 0) {
            for (names) |name| {
                if (std.mem.eql(u8, name, entry.name)) break;
            } else continue;
        }
        try jobs.append(a, .{ .map = entry.name });
    }
    var queue = Queue{ .io = io, .game = game, .g = &g, .base = &base, .options = options, .models = ref.models, .limit = limit, .jobs = jobs.items };
    queue.run(concurrency);
    var failed: usize = 0;
    for (jobs.items) |job| {
        if (job.failure) |err| {
            failed += 1;
            try line(w, .{ .map = job.map, .failure = @errorName(err) });
        } else if (job.result) |report| {
            try line(w, report);
        } else try line(w, .{ .map = job.map, .excluded = "pathless editor template" });
    }
    try w.flush();
    if (failed > 0) return error.MapCheckFailed;
}
