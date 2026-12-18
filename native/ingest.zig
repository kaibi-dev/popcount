//! Offline catalog compiler. Parse a capture and its matching export in a
//! scratch arena. The compiled archive outlives that arena, so an episode
//! retains only indexed engine data, never the export's JSON object tree.
const std = @import("std");
const graph = @import("catalog/catalog.zig");
const model = @import("catalog/model.zig");
const track = @import("core/track.zig");
const json = @import("ingest/json.zig");
const Builder = @import("ingest/attacks.zig").Builder;
const layers = @import("ingest/layers.zig");
const Text = json.Text;
const Allocator = std.mem.Allocator;
pub const Node = json.Node;
const digest = @import("ingest/digest.zig").digest;
pub const archive = @import("catalog/archive.zig");

fn validate(a: Allocator, s: Node, m: Node, hash: Text) !void {
    const meta = s.get("meta");
    const state = s.get("state");
    const geometry = s.get("geometry");
    const catalog = meta.get("backend").is("popcount-catalog");
    if (try s.read(u32, "schema") != 1 or try m.read(u32, "schema") != 1 or (!catalog and !meta.get("backend").is("bloons-agent")) or
        !m.get("patch").is(try meta.str("patch"))) return error.IncompatibleCapture;
    if (catalog and (!m.get("source").is("popcount-catalog") or !m.get("snapshotHash").is(hash))) return error.MismatchedSnapshot;
    if (!geometry.get("map").is(try meta.str("map")) or !s.get("geometryHash").is(try digest(a, geometry))) return error.MismatchedGeometry;
    if (m.has("binding")) {
        const binding = try m.items("binding");
        if (binding.len != 3 or !binding[0].is(try s.str("geometryHash")) or !binding[1].is(try meta.str("difficulty")) or !binding[2].is(try meta.str("mode"))) return error.MismatchedBinding;
    }
    if (meta.has("seed") and try meta.read(?i32, "seed") != try m.read(?i32, "seed")) return error.MismatchedSeed;
    if (try state.read(u32, "frame") != 0 or state.get("active").nonempty() or state.get("terminal").nonempty()) return error.ExpectedIdleCapture;
    const sell = try m.read(f32, "sellMultiplier");
    if (sell < 0 or sell > 1) return error.InvalidSellMultiplier;
    for (try s.items("towerDetails")) |detail| {
        const row = m.get("towers").get(try detail.get("stats").str("model"));
        const attacks = try detail.items("attacks");
        if (attacks.len != 1 or detail.get("buffs").nonempty()) return error.UnsupportedCapturedAttack;
        const weapons = try attacks[0].items("weapons");
        if (weapons.len != 1) return error.UnsupportedCapturedAttack;
        for ([_]Text{ "rate", "damage", "pierce" }) |key| if (try row.read(f64, key) != try weapons[0].read(f64, key)) return error.MismatchedWeapon;
    }
}

fn prepare(b: *Builder, r: Node, routes: @import("ingest/routes.zig").Routes, setup: *model.Inputs) !void {
    const caches = routes.caches;
    const id: u32 = @intCast(b.attacks.items.len);
    const attack = model.Attack{
        .projectile_name = "ProjectileModel_PreGamePrep",
        .step = @import("ingest/travel.zig").step,
        .clear = try @import("ingest/travel.zig").clearInterval(r),
        .lifetime = 0x7fffffff,
        .damage = try r.read(u32, "damage"),
        .pierce = try r.read(f32, "pierce"),
        .radius = try r.read(f32, "radius"),
        .period = 60,
        .rate = 1,
        .reach = 0,
        .camo = true,
        .sees_camo = true,
        .immune = try r.read(u32, "immune"),
    };
    try b.attacks.append(b.a, attack);
    if (attack.pierce < 1 or attack.damage < 1 or attack.radius < 0 or try r.read(f32, "fromExit") < 0) return error.InvalidPrep;
    const weapons = try b.a.alloc(model.Weapon, caches.len);
    const shots = try b.a.alloc(model.ExistingShot, caches.len);
    const offset = try r.read(f32, "fromExit");
    var i: usize = 0;
    for (caches, setup.paths, routes.lanes) |cache, path, name| {
        if (!path.visible() or path.next.len != 0 or std.mem.eql(u8, name, "PathBoss")) continue;
        const w = &weapons[i];
        const shot = &shots[i];
        defer i += 1;
        if (cache.count == 0) return error.MissingPrepCache;
        // PreGamePrep (1254f30) requests GetTrackEndPoints (129aac0)
        // excluding invulnerable points, even on paths with a leak marker.
        const pos = cache.sample(@max(0, path.exitDistance(cache) - offset));
        w.* = .{ .owner = -1, .attack = id, .pos = pos, .mode = .First, .income = 1, .ready = 0 };
        shot.* = .{ .id = @intCast(i + 1), .weapon = @intCast(i), .attack = id, .pos = pos, .dir = .{}, .ttl = attack.lifetime, .pierce = attack.pierce, .height = 0, .elapsed = 0, .rounds = 0, .hits = &.{}, .step = attack.step, .radius = attack.radius, .origin = pos };
    }
    setup.shots = shots[0..i];
    setup.weapons = weapons[0..i];
    setup.next_shot = @intCast(i + 1);
}

pub const Compiled = struct {
    data: graph.Definition,
    caches: []const track.Cache,
    snapshot: Node,
    items: []const Node,
};

pub fn compile(a: Allocator, s: Node, m: Node) !Compiled {
    const hash = try digest(a, s);
    try validate(a, s, m, hash);
    const geometry = s.get("geometry");
    const state = s.get("state");
    const meta = s.get("meta");
    const routes = try @import("ingest/routes.zig").load(a, geometry, m.get("routing"));
    const scene = try @import("ingest/terrain.zig").load(a, geometry, m.get("terrain"));
    const shop = try @import("ingest/shop.zig").load(a, s, m);
    var table = try layers.load(a, m.get("bloons"));
    var b = Builder{ .a = a, .layers = &table, .shop = &shop, .scene = scene };
    var models = @import("ingest/profiles.zig").Profiles{};
    const profiles = try models.load(&b);
    const inventory = if (m.has("geraldo")) try @import("ingest/items.zig").load(&b, m.get("geraldo")) else null;
    const powers = try @import("ingest/power_inventory.zig").load(&b, meta, m);
    const mode = meta.get("mode");
    const chimps = mode.is("Clicks") or mode.is("CHIMPS");
    const max = if (chimps and !meta.has("probe")) 1 else try m.value(f32, "maxLives", if (chimps or mode.is("Impoppable")) 1 else 5000);
    if (max < 1) return error.InvalidLives;
    var setup = model.Inputs{
        .seed = try m.value(i32, "seed", 0),
        .tick = try state.read(u32, "tick"),
        .lives = try state.read(f64, "lives"),
        .shield = try state.read(f64, "shield"),
        .allow_extra_shield = try m.value(bool, "canAddExtraShield", true),
        .cash = try state.read(f64, "availableCash"),
        .next_bloon = 1,
        .next_shot = 1,
        .paths = routes.paths,
        .terrain = scene.terrain,
        .layers = table.layers,
        .moab_tag = table.tags.get("Moabs") orelse 0,
        .encounters = table.encounters.items,
        .boss_stages = try @import("boss/compile_calendar.zig").compile(&table, meta.get("boss")),
        .centers = routes.centers,
        .attacks = &.{},
        .effects = b.effects.items,
        .weapons = &.{},
        .firing = 0,
        .schedule = &.{},
        .shots = &.{},
        .economy = .{ .farms = models.farms.items, .multiplier = if (chimps) 0 else try m.value(f32, "bonusIncome", 1), .max_lives = max },
    };
    if (m.has("streams")) {
        const streams = m.get("streams");
        setup.streams = try streams.record(a, @import("catalog/types/projectiles.zig").Streams.Spec, .{
            .attack = try b.register(streams.get("shot"), .payload),
        });
    }
    if (m.get("preGamePrep").exists()) try prepare(&b, m.get("preGamePrep"), routes, &setup);
    const map_script = try @import("ingest/maps.zig").load(a, m.get("routing").get("script"), scene, shop.rules, routes, &b);
    setup.effects = b.effects.items;
    setup.attacks = b.attacks.items;
    const play = try layers.freeplay(&table, m, try state.read(u32, "endRound"));
    const waves = try layers.rounds(&table, s, m);
    try @import("catalog/rounds.zig").fill(&play, a, try state.read(u32, "round"), waves, setup.seed);
    const def = graph.Definition{
        .schema = 1,
        .snapshot_hash = hash,
        .models_hash = try digest(a, m),
        .map = try meta.str("map"),
        .mode = try mode.string(),
        .player = try state.read(i64, "player"),
        .start = try state.read(u32, "round"),
        .end = try state.read(u32, "endRound"),
        .sell = try m.read(f32, "sellMultiplier"),
        .recharge = try m.value(f32, "shieldPerRound", 0),
        .max_shield = try m.value(f32, "maxShield", @floatCast(setup.shield)),
        .map_difficulty = try m.value(i32, "mapDifficulty", 0),
        .no_sell = chimps,
        .progressive = try m.flag("progressiveDifficulty"),
        .setup = setup,
        .lanes = routes.lanes,
        .split = routes.split,
        .maps = map_script,
        .info = table.info,
        .children_first = table.order,
        .super_tag = try table.tag("Super"),
        .path_points = routes.points,
        .disconnected = shop.disconnected,
        .excluded = shop.excluded,
        .rounds = waves,
        .freeplay = play,
        .profiles = profiles,
        .geraldo = inventory,
        .powers = powers,
        .degrees = if (m.has("degrees")) try m.get("degrees").decode(a, @import("catalog/types/paragon.zig").Rules) else null,
        .shop = shop.shop,
        .surfaces = try scene.surfaces(a, shop.rules),
        .knowledge = if (m.has("teamKnowledge")) try m.get("teamKnowledge").decode(a, @import("catalog/types/knowledge.zig").Spec) else null,
        .discounts = try shop.discounts(m),
        .initial = try shop.initial(state, m),
        .abilities = if (state.get("abilities").exists()) try state.get("abilities").decode(a, []const @import("powers/powers.zig").Captured) else &.{},
    };
    try def.validate(a, routes.caches);
    return .{ .data = def, .caches = routes.caches, .snapshot = s, .items = shop.items };
}

pub fn parse(a: Allocator, bytes: Text) !Node {
    if (bytes.len > 128 * 1024 * 1024) return error.SourceTooLarge;
    return Node.parse(a, if (std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) bytes[3..] else bytes);
}

/// The result is owned by the caller, allocated with page_allocator.
pub fn pack(snapshot: Text, models: Text) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try compile(a, try parse(a, snapshot), try parse(a, models));
    return encode(a, &c);
}

pub fn encode(a: Allocator, c: *const Compiled) ![]u8 {
    const metadata = try @import("ingest/metadata.zig").encode(a, c);
    return archive.write(&c.data, c.caches, metadata);
}

// The DLL exposes these bytes with pc_catalog_free. Only raw buffers and
// a static error name cross the object boundary.
pub fn compileBytes(snapshot: [*]const u8, n_snapshot: usize, models: [*]const u8, n_models: usize, bytes: *[*]u8, length: *usize) callconv(.c) ?[*:0]const u8 {
    const encoded = pack(snapshot[0..n_snapshot], models[0..n_models]) catch |err| return @errorName(err);
    bytes.* = encoded.ptr;
    length.* = encoded.len;
    return null;
}
